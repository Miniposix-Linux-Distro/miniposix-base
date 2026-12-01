//! Tokenizer: words keep quote information as marker characters, here-document
//! bodies are collected while lexing.

use std::iter::Peekable;
use std::str::Chars;

/// Next character is quoted: no expansion, no field splitting.
pub const LITERAL: char = '\u{1}';
/// Hard field separator produced by `"$@"`.
pub const FIELDSEP: char = '\u{2}';
/// Delimits a double-quoted region (its contents are quoted but expandable).
pub const DQ: char = '\u{3}';

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum OpKind {
    Semi,
    /// `;;` — separates `case` arms; unlike `;` it never joins two commands.
    DSemi,
    Amp,
    AndAnd,
    OrOr,
    Pipe,
    LParen,
    RParen,
    LBrace,
    RBrace,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum RedirKind {
    In,
    Out,
    Append,
    DupIn,
    DupOut,
    HereDoc,
    HereDocStrip,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Tok {
    Word(String),
    Op(OpKind),
    Redir(RedirKind, Option<i32>, Option<usize>),
    Newline,
    Eof,
}

pub struct Lexer<'a> {
    chars: Peekable<Chars<'a>>,
    /// Body and whether `$`/`$( )` are expanded (unquoted delimiter).
    pub heredocs: Vec<(String, bool)>,
    pending: Vec<(usize, String, bool, bool)>,
    next_heredoc: usize,
    awaiting_delim: Option<(usize, bool)>,
    pub incomplete: bool,
}

impl<'a> Lexer<'a> {
    pub fn new(src: &'a str) -> Self {
        Lexer {
            chars: src.chars().peekable(),
            heredocs: Vec::new(),
            pending: Vec::new(),
            next_heredoc: 0,
            awaiting_delim: None,
            incomplete: false,
        }
    }

    fn peek(&mut self) -> Option<char> {
        self.chars.peek().copied()
    }

    fn bump(&mut self) -> Option<char> {
        self.chars.next()
    }

    /// Reads one here-document body (until a line equal to the delimiter).
    fn read_heredoc(&mut self, delim: &str) -> Option<String> {
        let mut body = String::new();
        loop {
            let mut line = String::new();
            let mut saw_newline = false;
            while let Some(c) = self.bump() {
                if c == '\n' {
                    saw_newline = true;
                    break;
                }
                line.push(c);
            }
            if !saw_newline {
                // EOF before the delimiter: the command is incomplete
                self.incomplete = true;
                return None;
            }
            if line == delim {
                return Some(body);
            }
            body.push_str(&line);
            body.push('\n');
        }
    }

    pub fn tokenize(mut self) -> (Vec<Tok>, Vec<(String, bool)>, bool) {
        let mut toks = Vec::new();
        loop {
            let t = self.next_token();
            let end = matches!(t, Tok::Eof);
            toks.push(t);
            if end {
                break;
            }
        }
        let incomplete = self.incomplete;
        (toks, self.heredocs, incomplete)
    }

    fn next_token(&mut self) -> Tok {
        // whitespace (not newline)
        while let Some(c) = self.peek() {
            if c == ' ' || c == '\t' || c == '\r' {
                self.bump();
            } else {
                break;
            }
        }

        let Some(c) = self.peek() else {
            if !self.pending.is_empty() {
                self.incomplete = true;
            }
            return Tok::Eof;
        };

        match c {
            '\n' => {
                self.bump();
                while !self.pending.is_empty() {
                    let (idx, delim, strip, expand) = {
                        let p = &self.pending[0];
                        (p.0, p.1.clone(), p.2, p.3)
                    };
                    self.pending.remove(0);
                    match self.read_heredoc(&delim) {
                        Some(mut body) => {
                            if strip {
                                body = body
                                    .lines()
                                    .map(|l| l.trim_start_matches('\t'))
                                    .collect::<Vec<_>>()
                                    .join("\n")
                                    + "\n";
                            }
                            while self.heredocs.len() <= idx {
                                self.heredocs.push((String::new(), expand));
                            }
                            self.heredocs[idx] = (body, expand);
                        }
                        None => break,
                    }
                }
                Tok::Newline
            }
            '#' => {
                while let Some(c) = self.peek() {
                    if c == '\n' {
                        break;
                    }
                    self.bump();
                }
                self.next_token()
            }
            ';' => {
                self.bump();
                if self.peek() == Some(';') {
                    self.bump();
                    Tok::Op(OpKind::DSemi)
                } else {
                    Tok::Op(OpKind::Semi)
                }
            }
            '&' => {
                self.bump();
                if self.peek() == Some('&') {
                    self.bump();
                    Tok::Op(OpKind::AndAnd)
                } else {
                    Tok::Op(OpKind::Amp)
                }
            }
            '|' => {
                self.bump();
                if self.peek() == Some('|') {
                    self.bump();
                    Tok::Op(OpKind::OrOr)
                } else {
                    Tok::Op(OpKind::Pipe)
                }
            }
            '(' => {
                self.bump();
                Tok::Op(OpKind::LParen)
            }
            ')' => {
                self.bump();
                Tok::Op(OpKind::RParen)
            }
            '{' => {
                self.bump();
                Tok::Op(OpKind::LBrace)
            }
            '}' => {
                self.bump();
                Tok::Op(OpKind::RBrace)
            }
            '<' => {
                self.bump();
                match self.peek() {
                    Some('<') => {
                        self.bump();
                        let strip = if self.peek() == Some('-') {
                            self.bump();
                            true
                        } else {
                            false
                        };
                        let idx = self.next_heredoc;
                        self.next_heredoc += 1;
                        self.awaiting_delim = Some((idx, strip));
                        Tok::Redir(RedirKind::HereDoc, None, Some(idx))
                    }
                    Some('&') => {
                        self.bump();
                        Tok::Redir(RedirKind::DupIn, None, None)
                    }
                    _ => Tok::Redir(RedirKind::In, None, None),
                }
            }
            '>' => {
                self.bump();
                match self.peek() {
                    Some('>') => {
                        self.bump();
                        Tok::Redir(RedirKind::Append, None, None)
                    }
                    Some('&') => {
                        self.bump();
                        Tok::Redir(RedirKind::DupOut, None, None)
                    }
                    _ => Tok::Redir(RedirKind::Out, None, None),
                }
            }
            _ => self.lex_word(),
        }
    }

    fn lex_word(&mut self) -> Tok {
        let mut cur = String::new();
        let mut have = false;

        while let Some(c) = self.peek() {
            match c {
                ' ' | '\t' | '\r' | '\n' | ';' | '&' | '|' | '(' | ')' | '<' | '>' => break,
                '#' if !have => break,
                '}' if !have => break,
                '\'' => {
                    self.bump();
                    have = true;
                    for c in self.chars.by_ref() {
                        if c == '\'' {
                            break;
                        }
                        cur.push(LITERAL);
                        cur.push(c);
                    }
                }
                '"' => {
                    self.bump();
                    have = true;
                    cur.push(DQ);
                    // Inside $( ) a nested quote is independent of this one
                    // (POSIX 2.2.3), so it becomes its own quoted region.
                    let mut depth = 0i32;
                    while let Some(c) = self.bump() {
                        match c {
                            '"' if depth == 0 => break,
                            '"' => {
                                cur.push(DQ);
                                while let Some(n) = self.bump() {
                                    match n {
                                        '"' => break,
                                        '\\' => {
                                            if let Some(m) = self.bump() {
                                                match m {
                                                    '$' | '`' | '"' | '\\' | '\n' => {
                                                        if m != '\n' {
                                                            cur.push(LITERAL);
                                                            cur.push(m);
                                                        }
                                                    }
                                                    other => {
                                                        cur.push(LITERAL);
                                                        cur.push('\\');
                                                        cur.push(LITERAL);
                                                        cur.push(other);
                                                    }
                                                }
                                            }
                                        }
                                        n => cur.push(n),
                                    }
                                }
                                cur.push(DQ);
                            }
                            '\'' if depth > 0 => {
                                while let Some(n) = self.bump() {
                                    if n == '\'' {
                                        break;
                                    }
                                    cur.push(LITERAL);
                                    cur.push(n);
                                }
                            }
                            '\\' => {
                                if let Some(n) = self.bump() {
                                    match n {
                                        '$' | '`' | '"' | '\\' | '\n' => {
                                            if n != '\n' {
                                                cur.push(LITERAL);
                                                cur.push(n);
                                            }
                                        }
                                        other => {
                                            cur.push(LITERAL);
                                            cur.push('\\');
                                            cur.push(LITERAL);
                                            cur.push(other);
                                        }
                                    }
                                }
                            }
                            '$' => {
                                cur.push('$');
                                if self.peek() == Some('(') {
                                    self.bump();
                                    cur.push('(');
                                    depth += 1;
                                }
                            }
                            ')' if depth > 0 => {
                                depth -= 1;
                                cur.push(')');
                            }
                            c => cur.push(c),
                        }
                    }
                    cur.push(DQ);
                }
                '\\' => {
                    self.bump();
                    match self.bump() {
                        Some('\n') => {}
                        Some(n) => {
                            cur.push(LITERAL);
                            cur.push(n);
                            have = true;
                        }
                        None => {}
                    }
                }
                '$' => {
                    self.bump();
                    cur.push('$');
                    have = true;
                    match self.peek() {
                        Some('(') => {
                            let mut depth = 0;
                            // arithmetic $((...)) or command substitution $(...)
                            while let Some(c) = self.bump() {
                                cur.push(c);
                                match c {
                                    '(' => depth += 1,
                                    ')' => {
                                        depth -= 1;
                                        if depth == 0 {
                                            break;
                                        }
                                    }
                                    _ => {}
                                }
                            }
                        }
                        Some('{') => {
                            while let Some(c) = self.bump() {
                                cur.push(c);
                                if c == '}' {
                                    break;
                                }
                            }
                        }
                        _ => {}
                    }
                }
                c => {
                    // `2>` / `2>>` / `2<`: digits directly followed by a redirect
                    if c.is_ascii_digit() && have == false {
                        let mut digits = String::new();
                        digits.push(c);
                        self.bump();
                        while let Some(d) = self.peek() {
                            if d.is_ascii_digit() {
                                digits.push(d);
                                self.bump();
                            } else {
                                break;
                            }
                        }
                        if matches!(self.peek(), Some('<') | Some('>')) {
                            self.bump();
                            let fd: i32 = digits.parse().unwrap_or(1);
                            let kind = match self.peek() {
                                Some('>') => {
                                    self.bump();
                                    RedirKind::Append
                                }
                                Some('&') => {
                                    self.bump();
                                    if matches!(self.peek(), Some('<')) {
                                        self.bump();
                                        RedirKind::DupIn
                                    } else {
                                        RedirKind::DupOut
                                    }
                                }
                                Some('<') if false => RedirKind::In,
                                _ => RedirKind::Out,
                            };
                            return Tok::Redir(kind, Some(fd), None);
                        }
                        cur.push_str(&digits);
                        have = true;
                        continue;
                    }
                    self.bump();
                    cur.push(c);
                    have = true;
                }
            }
        }

        if let Some((idx, strip)) = self.awaiting_delim.take() {
            // A quoted delimiter disables expansion in the here-document body.
            let expand = !cur.contains(LITERAL) && !cur.contains(DQ);
            let delim = cur
                .chars()
                .filter(|c| *c != LITERAL && *c != DQ)
                .collect::<String>();
            self.pending.push((idx, delim, strip, expand));
        }

        if have {
            Tok::Word(cur)
        } else {
            // nothing consumed: avoid an infinite loop on stray characters
            Tok::Word(String::new())
        }
    }
}
