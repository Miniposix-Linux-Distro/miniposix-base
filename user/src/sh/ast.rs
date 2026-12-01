//! Shell abstract syntax tree.

use std::rc::Rc;

/// A word still holding `LITERAL` markers; expansion happens at execution time.
pub type Word = String;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Sep {
    Always,
    And,
    Or,
}

#[derive(Clone, Debug)]
pub struct AndOr {
    pub items: Vec<(Sep, Pipeline)>,
}

#[derive(Clone, Debug)]
pub struct Pipeline {
    pub negated: bool,
    pub cmds: Vec<Cmd>,
}

#[derive(Clone, Debug, Default)]
pub struct Simple {
    pub assigns: Vec<(String, Word)>,
    pub argv: Vec<Word>,
    pub redirs: Vec<Redir>,
}

#[derive(Clone, Debug)]
pub struct Redir {
    pub fd: i32,
    pub kind: RedirKind,
}

#[derive(Clone, Debug)]
pub enum RedirKind {
    Read(Word),
    Write(Word, bool),
    /// `n>&m` / `n<&m`
    Dup(i32),
    /// Index into the shell's here-document table.
    HereDoc(usize),
}

#[derive(Clone, Debug)]
pub enum Cmd {
    Simple(Simple),
    /// A compound command carrying its own redirections, as in
    /// `{ cmd; } > out` or `while read l; do :; done < in`.
    Redirs(Box<Cmd>, Vec<Redir>),
    Subshell(Vec<AndOr>),
    Group(Vec<AndOr>),
    /// (condition, body) branches followed by an optional else body.
    If(Vec<(Vec<AndOr>, Vec<AndOr>)>, Option<Vec<AndOr>>),
    For {
        var: String,
        words: Option<Vec<Word>>,
        body: Vec<AndOr>,
    },
    While {
        until: bool,
        cond: Vec<AndOr>,
        body: Vec<AndOr>,
    },
    Case {
        word: Word,
        arms: Vec<(Vec<Word>, Vec<AndOr>)>,
    },
    FuncDef {
        name: String,
        body: Rc<Cmd>,
    },
}
