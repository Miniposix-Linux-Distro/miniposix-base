//! Word expansion: `$var`, `${var:-word}`, `$(cmd)`, `$((expr))`, field
//! splitting on IFS and pathname expansion.

use super::lexer::{DQ, FIELDSEP, LITERAL};
use super::Shell;
use std::iter::Peekable;
use std::str::Chars;

pub type Cbuf = Vec<(char, bool)>; // (char, quoted)

fn push_str(out: &mut Cbuf, s: &str, quoted: bool) {
    for c in s.chars() {
        out.push((c, quoted));
    }
}

/// True when the word contains any quoting, so that an empty expansion still
/// produces one (empty) field: `""` and `"$unset"` are arguments, `$unset` is not.
fn has_quoting(raw: &str) -> bool {
    raw.chars().any(|c| c == DQ || c == LITERAL)
}

/// `"$@"` and `"$*"` with no parameters expand to no argument at all.
fn is_only_at(raw: &str) -> bool {
    let mut s = String::new();
    for c in raw.chars() {
        if c != DQ && c != LITERAL {
            s.push(c);
        }
    }
    s == "$@" || s == "$*"
}

/// Expands a word and splits it into fields (with globbing).
pub fn expand_fields(sh: &mut Shell, raw: &str) -> Vec<String> {
    let buf = expand_raw(sh, raw);
    let mut fields = split_fields(sh, &buf);
    if fields.is_empty() && has_quoting(raw) && !is_only_at(raw) {
        fields.push(Cbuf::new());
    }
    let mut out = Vec::new();
    for f in fields {
        out.extend(glob_expand(&f));
    }
    out
}

/// Expands a word without splitting: assignments, redirection targets.
pub fn expand_single(sh: &mut Shell, raw: &str) -> String {
    plain(&expand_raw(sh, raw))
}

/// Expands a pattern for `case`: glob characters are kept.
pub fn expand_pattern(sh: &mut Shell, raw: &str) -> String {
    plain(&expand_raw(sh, raw))
}

pub fn plain(buf: &Cbuf) -> String {
    buf.iter().map(|(c, _)| *c).collect()
}

fn expand_raw(sh: &mut Shell, raw: &str) -> Cbuf {
    let mut out = Cbuf::new();
    let mut chars = raw;
    // Tilde expansion: only at the start of a word and only unquoted.
    if raw.starts_with('~') {
        let end = raw.find('/').unwrap_or(raw.len());
        let user = &raw[1..end];
        let home = if user.is_empty() {
            sh.var_str("HOME")
        } else {
            home_of(user).unwrap_or_default()
        };
        if !home.is_empty() {
            push_str(&mut out, &home, true);
            chars = &raw[end..];
        }
    }
    let mut chars = chars.chars().peekable();
    let mut dq = false;
    while let Some(c) = chars.next() {
        match c {
            LITERAL => {
                if let Some(n) = chars.next() {
                    out.push((n, true));
                }
            }
            DQ => dq = !dq,
            '$' => expand_dollar(sh, &mut chars, &mut out, dq),
            c => out.push((c, dq)),
        }
    }
    out
}

fn expand_dollar(
    sh: &mut Shell,
    chars: &mut Peekable<Chars<'_>>,
    out: &mut Cbuf,
    quoted: bool,
) {
    match chars.peek().copied() {
        Some('(') => {
            chars.next();
            if chars.peek() == Some(&'(') {
                chars.next();
                let mut expr = String::new();
                let mut depth = 1;
                while let Some(c) = chars.next() {
                    match c {
                        '(' => {
                            depth += 1;
                            expr.push(c);
                        }
                        ')' => {
                            depth -= 1;
                            if depth == 0 {
                                break;
                            }
                            expr.push(c);
                        }
                        c => expr.push(c),
                    }
                }
                if chars.peek() == Some(&')') {
                    chars.next();
                }
                let v = eval_arith(sh, &expr);
                push_str(out, &v.to_string(), quoted);
            } else {
                let mut cmd = String::new();
                let mut depth = 1;
                while let Some(c) = chars.next() {
                    match c {
                        // quoting inside $( ) is independent of the outer word,
                        // so rebuild it as source text for the nested parse
                        DQ => cmd.push('"'),
                        LITERAL => {
                            if let Some(n) = chars.next() {
                                match n {
                                    // a backslash is re-emitted unchanged: `\n` inside
                                    // double quotes is data for the nested command
                                    '"' | '\'' | ' ' | '\t' | '$' | '`' | '*' | '?' | '['
                                    | ']' | '(' | ')' | ';' | '|' | '&' | '<' | '>' | '#' | '~' => {
                                        cmd.push('\\');
                                    }
                                    _ => {}
                                }
                                cmd.push(n);
                            }
                        }
                        '(' => {
                            depth += 1;
                            cmd.push(c);
                        }
                        ')' => {
                            depth -= 1;
                            if depth == 0 {
                                break;
                            }
                            cmd.push(c);
                        }
                        c => cmd.push(c),
                    }
                }
                let text = capture(sh, &cmd);
                push_str(out, text.trim_end_matches('\n'), quoted);
            }
        }
        Some('{') => {
            chars.next();
            let mut inner = String::new();
            let mut depth = 1;
            while let Some(c) = chars.next() {
                match c {
                    '{' => {
                        depth += 1;
                        inner.push(c)
                    }
                    '}' => {
                        depth -= 1;
                        if depth == 0 {
                            break;
                        }
                        inner.push(c)
                    }
                    c => inner.push(c),
                }
            }
            expand_braced(sh, &inner, out, quoted);
        }
        Some('@') => {
            chars.next();
            let args = sh.positional.clone();
            for (i, a) in args.iter().enumerate() {
                if i > 0 {
                    out.push((FIELDSEP, true));
                }
                push_str(out, a, true);
            }
        }
        Some('*') => {
            chars.next();
            let sep = sh
                .var_str("IFS")
                .chars()
                .next()
                .unwrap_or(' ');
            let joined = sh.positional.join(&sep.to_string());
            push_str(out, &joined, quoted);
        }
        Some(c) if c.is_ascii_digit() => {
            chars.next();
            let v = if c == '0' {
                sh.var_str("0")
            } else {
                sh
                    .positional
                    .get(c.to_digit(10).unwrap() as usize - 1)
                    .cloned()
                    .unwrap_or_default()
            };
            push_str(out, &v, quoted);
        }
        Some('?') => {
            chars.next();
            push_str(out, &sh.status.to_string(), quoted);
        }
        Some('#') => {
            chars.next();
            push_str(out, &sh.positional.len().to_string(), quoted);
        }
        Some('$') => {
            chars.next();
            push_str(out, &std::process::id().to_string(), quoted);
        }
        Some('-') => {
            chars.next();
            push_str(out, "himBH", quoted);
        }
        Some(c) if c.is_ascii_alphabetic() || c == '_' => {
            let mut name = String::new();
            while let Some(&c) = chars.peek() {
                if c.is_ascii_alphanumeric() || c == '_' {
                    name.push(c);
                    chars.next();
                } else {
                    break;
                }
            }
            let v = sh.var_str(&name);
            push_str(out, &v, quoted);
        }
        _ => out.push(('$', quoted)),
    }
}

/// Value of a parameter name: `$0`, `$1`.. come from the positional list.
fn param_value(sh: &Shell, name: &str) -> Option<String> {
    if name.is_empty() {
        return None;
    }
    if name.chars().all(|c| c.is_ascii_digit()) {
        let idx: usize = name.parse().unwrap_or(0);
        if idx == 0 {
            return Some(sh.var_str("0"));
        }
        return Some(sh.positional.get(idx - 1).cloned().unwrap_or_default());
    }
    sh.vars.get(name).cloned()
}

/// True when the parameter exists at all (positional: the argument is present).
fn param_is_set(sh: &Shell, name: &str) -> bool {
    if name.chars().all(|c| c.is_ascii_digit()) && !name.is_empty() {
        let idx: usize = name.parse().unwrap_or(0);
        return idx <= sh.positional.len();
    }
    sh.vars.contains_key(name)
}

fn expand_braced(sh: &mut Shell, inner: &str, out: &mut Cbuf, quoted: bool) {
    // ${#name}
    if let Some(name) = inner.strip_prefix('#') {
        if !name.is_empty() && !name.contains(':') {
            let v = param_value(sh, name).unwrap_or_default();
            push_str(out, &v.chars().count().to_string(), quoted);
            return;
        }
    }
    // ${name#pat} ${name##pat} ${name%pat} ${name%%pat}
    if let Some(pos) = inner.find(['#', '%']) {
        if pos > 0 {
            let mark = inner.as_bytes()[pos] as char;
            let name = &inner[..pos];
            let rest = &inner[pos..];
            let (pat, longest) = if rest.starts_with(&format!("{mark}{mark}")) {
                (&rest[2..], true)
            } else {
                (&rest[1..], false)
            };
            let pat = expand_single(sh, pat);
            let val = param_value(sh, name).unwrap_or_default();
            let trimmed = trim_match(&val, &pat, mark == '%', longest);
            push_str(out, &trimmed, quoted);
            return;
        }
    }
    // ${name:-word} ${name:=word} ${name:+word} ${name:?word}
    for op in [":-", ":=", ":+", ":?"] {
        if let Some(pos) = inner.find(op) {
            let name = &inner[..pos];
            let word = &inner[pos + 2..];
            let cur = param_value(sh, name).unwrap_or_default();
            let set = param_is_set(sh, name) && !cur.is_empty();
            match op {
                ":-" => {
                    let v = if set { cur } else { expand_single(sh, word) };
                    push_str(out, &v, quoted);
                }
                ":=" => {
                    let v = if set {
                        cur
                    } else {
                        let v = expand_single(sh, word);
                        sh.set_var(name, v.clone());
                        v
                    };
                    push_str(out, &v, quoted);
                }
                ":+" => {
                    if set {
                        let v = expand_single(sh, word);
                        push_str(out, &v, quoted);
                    }
                }
                _ => {
                    let v = if set { cur } else { expand_single(sh, word) };
                    push_str(out, &v, quoted);
                }
            }
            return;
        }
    }
    // ${name-word} ${name=word} ${name+word} ${name?word}
    for op in ["-", "=", "+", "?"] {
        if let Some(pos) = inner.find(op) {
            let name = &inner[..pos];
            if !name.is_empty()
                && name
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || c == '_')
            {
                let word = expand_single(sh, &inner[pos + 1..]);
                let cur = param_value(sh, name).unwrap_or_default();
                let set = !cur.is_empty() || param_is_set(sh, name);
                match op {
                    "-" => push_str(out, if set { &cur } else { &word }, quoted),
                    "=" => {
                        if set {
                            push_str(out, &cur, quoted);
                        } else {
                            sh.set_var(name, word.clone());
                            push_str(out, &word, quoted);
                        }
                    }
                    "+" => {
                        if set {
                            push_str(out, &word, quoted);
                        }
                    }
                    _ => {
                        if set {
                            push_str(out, &cur, quoted);
                        } else {
                            eprintln!("sh: {name}: {word}");
                            sh.status = 1;
                        }
                    }
                }
                return;
            }
        }
    }
    let v = param_value(sh, inner).unwrap_or_default();
    push_str(out, &v, quoted);
}

/// `${name#pat}` and friends: strips the shortest/longest matching prefix or
/// suffix, using the same wildcard rules as pathname expansion.
fn trim_match(val: &str, pat: &str, suffix: bool, longest: bool) -> String {
    let chars: Vec<char> = val.chars().collect();
    let n = chars.len();
    let mut best: Option<usize> = None;
    for i in 0..=n {
        let piece: String = if suffix {
            chars[n - i..].iter().collect()
        } else {
            chars[..i].iter().collect()
        };
        if wildcard(pat, &piece) {
            best = Some(i);
            if !longest {
                break;
            }
        }
    }
    match best {
        Some(0) | None => val.to_string(),
        Some(i) if suffix => chars[..n - i].iter().collect(),
        Some(i) => chars[i..].iter().collect(),
    }
}

fn home_of(user: &str) -> Option<String> {
    let text = std::fs::read_to_string("/etc/passwd").ok()?;
    for line in text.lines() {
        let f: Vec<&str> = line.split(':').collect();
        if f.first() == Some(&user) {
            return f.get(5).map(|s| s.to_string());
        }
    }
    None
}

/// Command substitution: fork, run the command in the child with stdout on a
/// pipe, and collect everything it wrote. No external shell is involved.
pub fn capture(sh: &mut Shell, cmd: &str) -> String {
    let _ = std::io::Write::flush(&mut std::io::stdout());
    let mut fds = [0i32; 2];
    if unsafe { libc::pipe(fds.as_mut_ptr()) } != 0 {
        return String::new();
    }
    let pid = unsafe { libc::fork() };
    if pid < 0 {
        unsafe {
            libc::close(fds[0]);
            libc::close(fds[1]);
        }
        return String::new();
    }
    if pid == 0 {
        unsafe {
            libc::close(fds[0]);
            libc::dup2(fds[1], 1);
            if fds[1] != 1 {
                libc::close(fds[1]);
            }
        }
        sh.reset_signals();
        sh.run_source(cmd);
        // builtins write through Rust's buffered stdout: flush before _exit,
        // which does not run destructors and would drop the data.
        let _ = std::io::Write::flush(&mut std::io::stdout());
        let code = if sh.exit_requested { sh.exit_code } else { sh.status };
        unsafe { libc::_exit(code) }
    }
    unsafe { libc::close(fds[1]) };
    let mut data = Vec::new();
    let mut buf = [0u8; 4096];
    loop {
        let n = unsafe {
            libc::read(
                fds[0],
                buf.as_mut_ptr() as *mut libc::c_void,
                buf.len(),
            )
        };
        if n <= 0 {
            break;
        }
        data.extend_from_slice(&buf[..n as usize]);
    }
    unsafe { libc::close(fds[0]) };
    let mut raw: libc::c_int = 0;
    unsafe { libc::waitpid(pid, &mut raw, 0) };
    sh.status = super::exec::exit_status(raw);
    String::from_utf8_lossy(&data).into_owned()
}

/// Here-document body expansion: `$` substitutions happen, quotes do not act
/// as quotes, and backslash escapes `$`, `` ` `` , `\` and newline.
pub fn expand_heredoc(sh: &mut Shell, body: &str) -> String {
    let mut out = Cbuf::new();
    let mut chars = body.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\\' => match chars.peek() {
                Some('$') | Some('`') | Some('\\') => {
                    let n = chars.next().unwrap();
                    out.push((n, true));
                }
                Some('\n') => {
                    chars.next();
                }
                _ => out.push(('\\', true)),
            },
            '$' => expand_dollar(sh, &mut chars, &mut out, true),
            other => out.push((other, true)),
        }
    }
    plain(&out)
}

// ---------------------------------------------------------------- arithmetic

struct Arith<'a> {
    s: &'a [char],
    i: usize,
    vars: Vec<(String, i64)>,
}

fn eval_arith(sh: &Shell, expr: &str) -> i64 {
    let chars: Vec<char> = expr.chars().collect();
    let mut a = Arith {
        s: &chars,
        i: 0,
        vars: sh
            .vars
            .iter()
            .map(|(k, v)| (k.clone(), v.parse::<i64>().unwrap_or(0)))
            .collect(),
    };
    a.logical_or()
}

impl Arith<'_> {
    fn peek(&self) -> Option<char> {
        self.s.get(self.i).copied()
    }
    fn bump(&mut self) -> Option<char> {
        let c = self.peek();
        if c.is_some() {
            self.i += 1;
        }
        c
    }
    fn skip_ws(&mut self) {
        while matches!(self.peek(), Some(c) if c.is_whitespace()) {
            self.i += 1;
        }
    }
    fn logical_or(&mut self) -> i64 {
        let mut v = self.logical_and();
        loop {
            self.skip_ws();
            if self.peek() == Some('|') && self.s.get(self.i + 1) == Some(&'|') {
                self.i += 2;
                let r = self.logical_and();
                v = if v != 0 || r != 0 { 1 } else { 0 };
            } else {
                return v;
            }
        }
    }
    fn logical_and(&mut self) -> i64 {
        let mut v = self.compare();
        loop {
            self.skip_ws();
            if self.peek() == Some('&') && self.s.get(self.i + 1) == Some(&'&') {
                self.i += 2;
                let r = self.compare();
                v = if v != 0 && r != 0 { 1 } else { 0 };
            } else {
                return v;
            }
        }
    }
    fn compare(&mut self) -> i64 {
        let mut v = self.sum();
        loop {
            self.skip_ws();
            let rest: String = self.s[self.i..].iter().take(2).collect();
            let op = if rest.starts_with("<=") || rest.starts_with(">=") || rest.starts_with("==")
                || rest.starts_with("!=")
            {
                rest.chars().take(2).collect::<String>()
            } else if rest.starts_with('<') || rest.starts_with('>') {
                rest.chars().take(1).collect()
            } else {
                return v;
            };
            self.i += op.len();
            let r = self.sum();
            v = match op.as_str() {
                "<" => (v < r) as i64,
                ">" => (v > r) as i64,
                "<=" => (v <= r) as i64,
                ">=" => (v >= r) as i64,
                "==" => (v == r) as i64,
                _ => (v != r) as i64,
            };
        }
    }
    fn sum(&mut self) -> i64 {
        let mut v = self.product();
        loop {
            self.skip_ws();
            match self.peek() {
                Some('+') => {
                    self.i += 1;
                    v += self.product();
                }
                Some('-') => {
                    self.i += 1;
                    v -= self.product();
                }
                _ => return v,
            }
        }
    }
    fn product(&mut self) -> i64 {
        let mut v = self.unary();
        loop {
            self.skip_ws();
            match self.peek() {
                Some('*') => {
                    self.i += 1;
                    v *= self.unary();
                }
                Some('/') => {
                    self.i += 1;
                    let r = self.unary();
                    v = if r == 0 { 0 } else { v / r };
                }
                Some('%') => {
                    self.i += 1;
                    let r = self.unary();
                    v = if r == 0 { 0 } else { v % r };
                }
                _ => return v,
            }
        }
    }
    fn unary(&mut self) -> i64 {
        self.skip_ws();
        match self.peek() {
            Some('-') => {
                self.i += 1;
                -self.unary()
            }
            Some('+') => {
                self.i += 1;
                self.unary()
            }
            Some('!') => {
                self.i += 1;
                (self.unary() == 0) as i64
            }
            Some('~') => {
                self.i += 1;
                !self.unary()
            }
            _ => self.atom(),
        }
    }
    fn atom(&mut self) -> i64 {
        self.skip_ws();
        match self.peek() {
            Some('(') => {
                self.i += 1;
                let v = self.logical_or();
                self.skip_ws();
                if self.peek() == Some(')') {
                    self.i += 1;
                }
                v
            }
            Some(c) if c.is_ascii_digit() => {
                let mut n: i64 = 0;
                while let Some(c) = self.peek() {
                    if let Some(d) = c.to_digit(10) {
                        n = n * 10 + d as i64;
                        self.i += 1;
                    } else {
                        break;
                    }
                }
                n
            }
            Some(c) if c.is_ascii_alphabetic() || c == '_' => {
                let mut name = String::new();
                while let Some(c) = self.peek() {
                    if c.is_ascii_alphanumeric() || c == '_' {
                        name.push(c);
                        self.i += 1;
                    } else {
                        break;
                    }
                }
                self.vars
                    .iter()
                    .find(|(k, _)| *k == name)
                    .map(|(_, v)| *v)
                    .unwrap_or(0)
            }
            _ => 0,
        }
    }
}

// ------------------------------------------------------------ field splitting

fn split_fields(sh: &Shell, buf: &Cbuf) -> Vec<Cbuf> {
    let ifs: Vec<char> = sh.var_str("IFS").chars().collect();
    let mut fields = Vec::new();
    let mut cur: Cbuf = Vec::new();
    let mut have = false;
    for (c, q) in buf {
        if *c == FIELDSEP {
            if have {
                fields.push(std::mem::take(&mut cur));
                have = false;
            }
            continue;
        }
        if !*q && ifs.contains(c) {
            if have {
                fields.push(std::mem::take(&mut cur));
                have = false;
            }
            continue;
        }
        cur.push((*c, *q));
        have = true;
    }
    if have {
        fields.push(cur);
    }
    fields
}

// -------------------------------------------------------- pathname expansion

fn has_magic(buf: &Cbuf) -> bool {
    buf.iter()
        .any(|(c, q)| !*q && (*c == '*' || *c == '?' || *c == '['))
}

fn glob_expand(field: &Cbuf) -> Vec<String> {
    if !has_magic(field) {
        return vec![plain(field)];
    }
    let path = plain(field);
    let absolute = path.starts_with('/');
    let comps: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();
    let mut results: Vec<String> = vec![if absolute {
        "/".to_string()
    } else {
        String::new()
    }];

    for (i, comp) in comps.iter().enumerate() {
        let magic = comp.contains('*') || comp.contains('?') || comp.contains('[');
        let mut next = Vec::new();
        for base in &results {
            if magic {
                let dir = if base.is_empty() { "." } else { base.as_str() };
                if let Ok(rd) = std::fs::read_dir(dir) {
                    for e in rd.flatten() {
                        let name = e.file_name().to_string_lossy().into_owned();
                        if name.starts_with('.') && !comp.starts_with('.') {
                            continue;
                        }
                        if wildcard(comp, &name) {
                            next.push(join_path(base, &name));
                        }
                    }
                }
            } else {
                let candidate = join_path(base, comp);
                let check = if candidate.is_empty() {
                    comp.to_string()
                } else {
                    candidate.clone()
                };
                if i + 1 < comps.len() || std::path::Path::new(&check).exists() {
                    next.push(candidate);
                }
            }
        }
        results = next;
        if results.is_empty() {
            break;
        }
    }
    if results.is_empty() {
        // POSIX XCU 2.6.6: a pattern that matches nothing stays as written.
        return vec![path];
    }
    results.sort();
    results
}

fn join_path(base: &str, name: &str) -> String {
    if base.is_empty() {
        name.to_string()
    } else if base == "/" {
        format!("/{name}")
    } else {
        format!("{base}/{name}")
    }
}

/// Shell wildcard match: `*`, `?`, `[...]`, `[!...]`.
pub fn wildcard(pat: &str, s: &str) -> bool {
    let p: Vec<char> = pat.chars().collect();
    let t: Vec<char> = s.chars().collect();
    wc(&p, 0, &t, 0)
}

fn wc(p: &[char], mut pi: usize, t: &[char], mut ti: usize) -> bool {
    while pi < p.len() {
        match p[pi] {
            '*' => {
                while pi + 1 < p.len() && p[pi + 1] == '*' {
                    pi += 1;
                }
                if pi + 1 == p.len() {
                    return true;
                }
                for k in ti..=t.len() {
                    if wc(p, pi + 1, t, k) {
                        return true;
                    }
                }
                return false;
            }
            '?' => {
                if ti >= t.len() {
                    return false;
                }
                pi += 1;
                ti += 1;
            }
            '[' => {
                if ti >= t.len() {
                    return false;
                }
                let mut j = pi + 1;
                let negate = j < p.len() && (p[j] == '!' || p[j] == '^');
                if negate {
                    j += 1;
                }
                let mut matched = false;
                let mut first = true;
                while j < p.len() && (p[j] != ']' || first) {
                    first = false;
                    if j + 2 < p.len() && p[j + 1] == '-' && p[j + 2] != ']' {
                        if t[ti] >= p[j] && t[ti] <= p[j + 2] {
                            matched = true;
                        }
                        j += 3;
                    } else {
                        if p[j] == t[ti] {
                            matched = true;
                        }
                        j += 1;
                    }
                }
                if j >= p.len() {
                    // unterminated class: treat '[' literally
                    if t[ti] != '[' {
                        return false;
                    }
                    pi += 1;
                    ti += 1;
                    continue;
                }
                if matched == negate {
                    return false;
                }
                pi = j + 1;
                ti += 1;
            }
            c => {
                if ti >= t.len() || t[ti] != c {
                    return false;
                }
                pi += 1;
                ti += 1;
            }
        }
    }
    ti == t.len()
}
