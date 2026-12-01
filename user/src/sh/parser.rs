//! Recursive-descent parser for the POSIX shell grammar subset we support:
//! lists, pipelines, if/for/while/until/case, groups and functions.

use super::ast::*;
use super::lexer::{OpKind, RedirKind as LexRedir, Tok};

pub struct Parser {
    toks: Vec<Tok>,
    pos: usize,
}

pub enum ParseError {
    Incomplete,
    Syntax(String),
}

type PResult<T> = Result<T, ParseError>;

impl Parser {
    pub fn new(toks: Vec<Tok>) -> Self {
        Parser { toks, pos: 0 }
    }

    fn peek(&self) -> &Tok {
        self.toks.get(self.pos).unwrap_or(&Tok::Eof)
    }

    fn peek_at(&self, n: usize) -> &Tok {
        self.toks.get(self.pos + n).unwrap_or(&Tok::Eof)
    }

    fn bump(&mut self) -> Tok {
        let t = self.toks.get(self.pos).cloned().unwrap_or(Tok::Eof);
        if self.pos < self.toks.len() {
            self.pos += 1;
        }
        t
    }

    fn word_of(&self) -> Option<&str> {
        match self.peek() {
            Tok::Word(w) => Some(w.as_str()),
            _ => None,
        }
    }

    fn skip_newlines(&mut self) {
        while matches!(self.peek(), Tok::Newline) {
            self.bump();
        }
    }

    fn eat_word(&mut self, s: &str) -> bool {
        if self.word_of() == Some(s) {
            self.bump();
            true
        } else {
            false
        }
    }

    pub fn parse_program(&mut self) -> PResult<Vec<AndOr>> {
        let list = self.parse_andor_list(&[])?;
        self.skip_newlines();
        if !matches!(self.peek(), Tok::Eof) {
            return Err(ParseError::Syntax("unexpected token".into()));
        }
        Ok(list)
    }

    /// Parses commands until one of `stop` keywords, `)`, `}` or EOF.
    fn parse_andor_list(&mut self, stop: &[&str]) -> PResult<Vec<AndOr>> {
        let mut out = Vec::new();
        loop {
            self.skip_newlines();
            while matches!(self.peek(), Tok::Op(OpKind::Semi)) {
                self.bump();
                self.skip_newlines();
            }
            match self.peek() {
                Tok::Eof => break,
                Tok::Op(OpKind::RParen) | Tok::Op(OpKind::RBrace) | Tok::Op(OpKind::DSemi) => break,
                Tok::Word(w) if stop.contains(&w.as_str()) => break,
                _ => {}
            }
            if matches!(self.peek(), Tok::Eof) {
                break;
            }
            let ao = self.parse_andor()?;
            out.push(ao);
            self.skip_newlines();
        }
        Ok(out)
    }

    fn parse_andor(&mut self) -> PResult<AndOr> {
        let mut items = Vec::new();
        let first = self.parse_pipeline()?;
        items.push((Sep::Always, first));
        loop {
            let sep = match self.peek() {
                Tok::Op(OpKind::AndAnd) => Sep::And,
                Tok::Op(OpKind::OrOr) => Sep::Or,
                _ => break,
            };
            self.bump();
            self.skip_newlines();
            let p = self.parse_pipeline()?;
            items.push((sep, p));
        }
        Ok(AndOr { items })
    }

    fn parse_pipeline(&mut self) -> PResult<Pipeline> {
        let mut negated = false;
        if self.eat_word("!") {
            negated = true;
        }
        let mut cmds = vec![self.parse_command()?];
        while matches!(self.peek(), Tok::Op(OpKind::Pipe)) {
            self.bump();
            self.skip_newlines();
            cmds.push(self.parse_command()?);
        }
        Ok(Pipeline { negated, cmds })
    }

    fn expect_word(&mut self, kw: &str) -> PResult<()> {
        self.skip_newlines();
        if self.eat_word(kw) {
            Ok(())
        } else if matches!(self.peek(), Tok::Eof) {
            // The line ended early: an interactive shell must ask for more.
            Err(ParseError::Incomplete)
        } else {
            Err(ParseError::Syntax(format!("expected '{kw}'")))
        }
    }

    /// Parses a command and then any redirections written after a compound
    /// command (`done < in`, `fi > out`). Those belong to the compound as a
    /// whole, so they are wrapped instead of being dropped.
    fn parse_command(&mut self) -> PResult<Cmd> {
        let cmd = self.parse_command_inner()?;
        let mut redirs = Vec::new();
        while matches!(self.peek(), Tok::Redir(..)) {
            redirs.push(self.parse_redir()?);
        }
        if redirs.is_empty() {
            Ok(cmd)
        } else {
            Ok(Cmd::Redirs(Box::new(cmd), redirs))
        }
    }

    fn parse_redir(&mut self) -> PResult<Redir> {
        let Tok::Redir(kind, fd, heredoc) = self.bump() else {
            return Err(ParseError::Syntax("expected redirection".into()));
        };
        let target_fd = fd.unwrap_or(match kind {
            LexRedir::In | LexRedir::DupIn | LexRedir::HereDoc | LexRedir::HereDocStrip => 0,
            _ => 1,
        });
        let rk = match kind {
            LexRedir::In => RedirKind::Read(self.next_word()?),
            LexRedir::Out => RedirKind::Write(self.next_word()?, false),
            LexRedir::Append => RedirKind::Write(self.next_word()?, true),
            LexRedir::DupIn | LexRedir::DupOut => {
                let w = self.next_word()?;
                RedirKind::Dup(w.parse().unwrap_or(-1))
            }
            LexRedir::HereDoc | LexRedir::HereDocStrip => {
                self.next_word()?;
                RedirKind::HereDoc(heredoc.unwrap_or(0))
            }
        };
        Ok(Redir {
            fd: target_fd,
            kind: rk,
        })
    }

    fn parse_command_inner(&mut self) -> PResult<Cmd> {
        self.skip_newlines();
        match self.peek().clone() {
            Tok::Op(OpKind::LParen) => {
                self.bump();
                let body = self.parse_andor_list(&[])?;
                self.skip_newlines();
                if !matches!(self.bump(), Tok::Op(OpKind::RParen)) {
                    return Err(ParseError::Syntax("expected ')'".into()));
                }
                Ok(Cmd::Subshell(body))
            }
            Tok::Op(OpKind::LBrace) => {
                self.bump();
                let body = self.parse_andor_list(&[])?;
                self.skip_newlines();
                if !matches!(self.bump(), Tok::Op(OpKind::RBrace)) {
                    return Err(ParseError::Syntax("expected '}'".into()));
                }
                Ok(Cmd::Group(body))
            }
            Tok::Word(w) => match w.as_str() {
                "if" => self.parse_if(),
                "for" => self.parse_for(),
                "while" => self.parse_while(false),
                "until" => self.parse_while(true),
                "case" => self.parse_case(),
                _ => {
                    // function definition: name ( ) compound-command
                    if matches!(self.peek_at(1), Tok::Op(OpKind::LParen))
                        && matches!(self.peek_at(2), Tok::Op(OpKind::RParen))
                    {
                        let name = w.clone();
                        self.bump();
                        self.bump();
                        self.bump();
                        self.skip_newlines();
                        let body = self.parse_command()?;
                        return Ok(Cmd::FuncDef {
                            name,
                            body: std::rc::Rc::new(body),
                        });
                    }
                    self.parse_simple()
                }
            },
            _ => self.parse_simple(),
        }
    }

    fn parse_if(&mut self) -> PResult<Cmd> {
        self.bump(); // if
        let mut branches = Vec::new();
        let cond = self.parse_andor_list(&["then"])?;
        self.expect_word("then")?;
        let body = self.parse_andor_list(&["elif", "else", "fi"])?;
        branches.push((cond, body));

        let mut else_body = None;
        loop {
            if self.eat_word("elif") {
                let cond = self.parse_andor_list(&["then"])?;
                self.expect_word("then")?;
                let body = self.parse_andor_list(&["elif", "else", "fi"])?;
                branches.push((cond, body));
                continue;
            }
            if self.eat_word("else") {
                else_body = Some(self.parse_andor_list(&["fi"])?);
            }
            self.expect_word("fi")?;
            break;
        }
        Ok(Cmd::If(branches, else_body))
    }

    fn parse_for(&mut self) -> PResult<Cmd> {
        self.bump(); // for
        self.skip_newlines();
        let var = match self.bump() {
            Tok::Word(w) => w,
            _ => return Err(ParseError::Syntax("expected name after for".into())),
        };
        self.skip_newlines();
        let mut words = None;
        if self.eat_word("in") {
            let mut list = Vec::new();
            loop {
                match self.peek() {
                    Tok::Word(_) => {
                        if let Tok::Word(w) = self.bump() {
                            list.push(w);
                        }
                    }
                    _ => break,
                }
            }
            words = Some(list);
            self.skip_newlines();
        }
        while matches!(self.peek(), Tok::Op(OpKind::Semi)) {
            self.bump();
            self.skip_newlines();
        }
        self.expect_word("do")?;
        let body = self.parse_andor_list(&["done"])?;
        self.expect_word("done")?;
        Ok(Cmd::For { var, words, body })
    }

    fn parse_while(&mut self, until: bool) -> PResult<Cmd> {
        self.bump(); // while | until
        let cond = self.parse_andor_list(&["do"])?;
        self.expect_word("do")?;
        let body = self.parse_andor_list(&["done"])?;
        self.expect_word("done")?;
        Ok(Cmd::While { until, cond, body })
    }

    fn parse_case(&mut self) -> PResult<Cmd> {
        self.bump(); // case
        self.skip_newlines();
        let word = match self.bump() {
            Tok::Word(w) => w,
            _ => return Err(ParseError::Syntax("expected word after case".into())),
        };
        self.skip_newlines();
        self.expect_word("in")?;
        let mut arms = Vec::new();
        loop {
            self.skip_newlines();
            while matches!(self.peek(), Tok::Op(OpKind::Semi)) {
                self.bump();
                self.skip_newlines();
            }
            if self.eat_word("esac") {
                break;
            }
            if matches!(self.peek(), Tok::Eof) {
                return Err(ParseError::Incomplete);
            }
            // optional leading '('
            if matches!(self.peek(), Tok::Op(OpKind::LParen)) {
                self.bump();
            }
            let mut pats = Vec::new();
            loop {
                match self.bump() {
                    Tok::Word(w) => pats.push(w),
                    _ => return Err(ParseError::Syntax("expected case pattern".into())),
                }
                if matches!(self.peek(), Tok::Op(OpKind::Pipe)) {
                    self.bump();
                    continue;
                }
                break;
            }
            if !matches!(self.bump(), Tok::Op(OpKind::RParen)) {
                return Err(ParseError::Syntax("expected ')' after case pattern".into()));
            }
            let body = self.parse_andor_list(&["esac"])?;
            arms.push((pats, body));
            self.skip_newlines();
            if matches!(self.peek(), Tok::Op(OpKind::Semi) | Tok::Op(OpKind::DSemi)) {
                self.bump();
            }
        }
        Ok(Cmd::Case { word, arms })
    }

    fn parse_simple(&mut self) -> PResult<Cmd> {
        let mut s = Simple::default();
        let mut seen_word = false;
        loop {
            match self.peek().clone() {
                Tok::Word(w) => {
                    self.bump();
                    if !seen_word {
                        if let Some((name, value)) = split_assignment(&w) {
                            s.assigns.push((name, value));
                            continue;
                        }
                        seen_word = true;
                    }
                    s.argv.push(w);
                }
                Tok::Redir(..) => {
                    seen_word = true;
                    let r = self.parse_redir()?;
                    s.redirs.push(r);
                }
                _ => break,
            }
        }
        Ok(Cmd::Simple(s))
    }

    fn next_word(&mut self) -> PResult<Word> {
        match self.bump() {
            Tok::Word(w) => Ok(w),
            Tok::Eof => Err(ParseError::Incomplete),
            _ => Err(ParseError::Syntax("expected word".into())),
        }
    }
}

fn split_assignment(w: &Word) -> Option<(String, Word)> {
    let (name, value) = w.split_once('=')?;
    if name.is_empty()
        || !name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_')
        || name.chars().next().map(|c| c.is_ascii_digit()).unwrap_or(true)
    {
        return None;
    }
    Some((name.to_string(), value.to_string()))
}
