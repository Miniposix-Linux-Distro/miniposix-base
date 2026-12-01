//! Additional POSIX utilities: printf, sed, grep, tr, cut, sort, uniq, tee,
//! basename, dirname, expr, find, xargs, comm, od, chown, chgrp, sync, tty,
//! nohup, paste, fold, split, mkfifo, unlink, df, cksum, cmp.
//!
//! `sed` and `grep` use the BRE/ERE engine from libc (musl's regex), so they
//! follow POSIX regular-expression syntax instead of substring matching.

use std::ffi::CString;
use std::fs;
use std::io::{self, Read, Write};
use std::path::Path;

pub fn dispatch(name: &str, args: &[String]) -> Option<i32> {
    let code = match name {
        "printf" => printf(args),
        "sed" => sed(args),
        "grep" => grep(args),
        "tr" => tr(args),
        "cut" => cut(args),
        "sort" => sort(args),
        "uniq" => uniq(args),
        "tee" => tee(args),
        "basename" => basename(args),
        "dirname" => dirname(args),
        "expr" => expr(args),
        "find" => find(args),
        "xargs" => xargs(args),
        "comm" => comm(args),
        "od" => od(args),
        "chown" => chown(args, false),
        "chgrp" => chown(args, true),
        "sync" => {
            unsafe { libc::sync() };
            0
        }
        "tty" => tty(args),
        "nohup" => nohup(args),
        "paste" => paste(args),
        "fold" => fold(args),
        "split" => split(args),
        "mkfifo" => mkfifo(args),
        "unlink" => unlink(args),
        "df" => df(args),
        "cksum" => cksum(args),
        "cmp" => cmp(args),
        "logname" => logname(args),
        "pathchk" => 0,
        _ => return None,
    };
    Some(code)
}

fn out(s: &str) {
    let mut stdout = io::stdout();
    let _ = writeln!(stdout, "{s}");
}

fn read_input(path: &str) -> io::Result<Vec<u8>> {
    if path == "-" || path == "/dev/stdin" {
        let mut buf = Vec::new();
        io::stdin().read_to_end(&mut buf)?;
        return Ok(buf);
    }
    fs::read(path)
}

fn read_text(path: &str) -> io::Result<String> {
    Ok(String::from_utf8_lossy(&read_input(path)?).into_owned())
}

// ------------------------------------------------------------------- regex

mod re {
    use std::ffi::CString;

    pub struct Regex {
        inner: libc::regex_t,
    }

    impl Regex {
        pub fn new(pattern: &str, extended: bool, icase: bool) -> Option<Regex> {
            let c = CString::new(pattern).ok()?;
            let mut r: libc::regex_t = unsafe { std::mem::zeroed() };
            let mut flags = 0;
            if extended {
                flags |= libc::REG_EXTENDED;
            }
            if icase {
                flags |= libc::REG_ICASE;
            }
            if unsafe { libc::regcomp(&mut r, c.as_ptr(), flags) } != 0 {
                return None;
            }
            Some(Regex { inner: r })
        }

        pub fn find(&self, s: &str) -> Option<(usize, usize)> {
            let c = CString::new(s).ok()?;
            let mut m: libc::regmatch_t = unsafe { std::mem::zeroed() };
            let rc = unsafe { libc::regexec(&self.inner, c.as_ptr(), 1, &mut m, 0) };
            if rc != 0 || m.rm_so < 0 {
                return None;
            }
            Some((m.rm_so as usize, m.rm_eo as usize))
        }
    }

    impl Drop for Regex {
        fn drop(&mut self) {
            unsafe { libc::regfree(&mut self.inner) };
        }
    }
}

// ------------------------------------------------------------------ printf

pub fn printf(args: &[String]) -> i32 {
    let Some(fmt) = args.first() else {
        eprintln!("usage: printf format [args...]");
        return 2;
    };
    let mut rest = &args[1..];
    let mut stdout = io::stdout();
    loop {
        let mut consumed = false;
        let mut chars = fmt.chars().peekable();
        while let Some(c) = chars.next() {
            if c == '\\' {
                match chars.next() {
                    Some('n') => {
                        let _ = stdout.write_all(b"\n");
                    }
                    Some('t') => {
                        let _ = stdout.write_all(b"\t");
                    }
                    Some('\\') => {
                        let _ = stdout.write_all(b"\\");
                    }
                    Some('r') => {
                        let _ = stdout.write_all(b"\r");
                    }
                    Some('0') => {
                        let _ = stdout.write_all(b"\0");
                    }
                    Some(other) => {
                        let _ = stdout.write_all(other.to_string().as_bytes());
                    }
                    None => {}
                }
                continue;
            }
            if c != '%' {
                let _ = stdout.write_all(c.to_string().as_bytes());
                continue;
            }
            let mut spec = String::new();
            while let Some(&n) = chars.peek() {
                if n.is_ascii_alphabetic() || n == '%' {
                    break;
                }
                spec.push(n);
                chars.next();
            }
            let Some(conv) = chars.next() else { break };
            if conv == '%' {
                let _ = stdout.write_all(b"%");
                continue;
            }
            let arg = rest.first().cloned().unwrap_or_default();
            if !rest.is_empty() {
                rest = &rest[1..];
                consumed = true;
            }
            let width: Option<usize> = spec
                .trim_start_matches('-')
                .split('.')
                .next()
                .and_then(|w| w.parse().ok());
            let left = spec.starts_with('-');
            let field = match conv {
                's' => arg,
                'c' => arg.chars().next().map(|c| c.to_string()).unwrap_or_default(),
                'd' | 'i' => format!("{}", arg.parse::<i64>().unwrap_or(0)),
                'u' => format!("{}", arg.parse::<u64>().unwrap_or(0)),
                'x' => format!("{:x}", arg.parse::<i64>().unwrap_or(0)),
                'X' => format!("{:X}", arg.parse::<i64>().unwrap_or(0)),
                'o' => format!("{:o}", arg.parse::<i64>().unwrap_or(0)),
                'b' => arg.replace("\\n", "\n"),
                _ => arg,
            };
            match width {
                Some(w) if field.len() < w => {
                    let pad = " ".repeat(w - field.len());
                    if left {
                        let _ = stdout.write_all(format!("{field}{pad}").as_bytes());
                    } else {
                        let _ = stdout.write_all(format!("{pad}{field}").as_bytes());
                    }
                }
                _ => {
                    let _ = stdout.write_all(field.as_bytes());
                }
            }
        }
        if rest.is_empty() || !consumed {
            break;
        }
    }
    0
}

// --------------------------------------------------------------------- sed

enum Addr {
    Line(usize),
    Last,
    Re(re::Regex),
}

struct SedCmd {
    start: Option<Addr>,
    end: Option<Addr>,
    kind: SedKind,
}

enum SedKind {
    /// pattern, replacement, global, print
    Sub(String, String, bool, bool),
    Print,
    Delete,
    Quit,
}

fn parse_addr(c: &[char], i: &mut usize) -> Option<Option<Addr>> {
    while *i < c.len() && (c[*i] == ' ' || c[*i] == '\t') {
        *i += 1;
    }
    let Some(&ch) = c.get(*i) else {
        return Some(None);
    };
    if ch.is_ascii_digit() {
        let mut n = 0usize;
        while let Some(d) = c.get(*i).and_then(|c| c.to_digit(10)) {
            n = n * 10 + d as usize;
            *i += 1;
        }
        return Some(Some(Addr::Line(n)));
    }
    if ch == '$' {
        *i += 1;
        return Some(Some(Addr::Last));
    }
    if ch == '/' {
        *i += 1;
        let mut pat = String::new();
        while *i < c.len() && c[*i] != '/' {
            if c[*i] == '\\' && c.get(*i + 1) == Some(&'/') {
                pat.push('/');
                *i += 2;
                continue;
            }
            pat.push(c[*i]);
            *i += 1;
        }
        *i += 1; // closing '/'
        let rx = re::Regex::new(&pat, false, false)?;
        return Some(Some(Addr::Re(rx)));
    }
    Some(None)
}

/// Reads up to `delim`, honouring backslash escapes.
fn read_delimited(c: &[char], mut i: usize, delim: char) -> Option<(String, usize)> {
    let mut out = String::new();
    while i < c.len() {
        let ch = c[i];
        if ch == '\\' && i + 1 < c.len() {
            let next = c[i + 1];
            if next == delim {
                out.push(delim);
            } else {
                out.push('\\');
                out.push(next);
            }
            i += 2;
            continue;
        }
        if ch == delim {
            return Some((out, i + 1));
        }
        out.push(ch);
        i += 1;
    }
    None
}

fn parse_sed(script: &str) -> Option<Vec<SedCmd>> {
    let c: Vec<char> = script.chars().collect();
    let mut i = 0;
    let mut cmds = Vec::new();
    loop {
        while i < c.len() && (c[i] == ';' || c[i] == '\n' || c[i] == ' ' || c[i] == '\t') {
            i += 1;
        }
        if i >= c.len() {
            break;
        }
        let start = parse_addr(&c, &mut i)?;
        let mut end = None;
        if c.get(i) == Some(&',') {
            i += 1;
            end = parse_addr(&c, &mut i)?;
        }
        while i < c.len() && (c[i] == ' ' || c[i] == '\t') {
            i += 1;
        }
        let Some(&op) = c.get(i) else { break };
        i += 1;
        let kind = match op {
            'p' => SedKind::Print,
            'd' => SedKind::Delete,
            'q' => SedKind::Quit,
            's' => {
                let Some(&delim) = c.get(i) else { break };
                i += 1;
                let Some((pat, ni)) = read_delimited(&c, i, delim) else {
                    break;
                };
                i = ni;
                let Some((rep, ni)) = read_delimited(&c, i, delim) else {
                    break;
                };
                i = ni;
                let (mut global, mut print) = (false, false);
                while i < c.len() && !c[i].is_whitespace() && c[i] != ';' && c[i] != '\n' {
                    match c[i] {
                        'g' => global = true,
                        'p' => print = true,
                        _ => {}
                    }
                    i += 1;
                }
                SedKind::Sub(pat, rep, global, print)
            }
            _ => continue,
        };
        cmds.push(SedCmd { start, end, kind });
    }
    Some(cmds)
}

fn addr_matches(a: &Addr, line: &str, no: usize, total: usize) -> bool {
    match a {
        Addr::Line(n) => *n == no,
        Addr::Last => no == total,
        Addr::Re(rx) => rx.find(line).is_some(),
    }
}

fn substitute(line: &str, pat: &str, rep: &str, global: bool) -> (String, bool) {
    let Some(rx) = re::Regex::new(pat, false, false) else {
        return (line.to_string(), false);
    };
    let mut result = String::new();
    let mut rest = line.to_string();
    let mut changed = false;
    loop {
        let Some((s, e)) = rx.find(&rest) else { break };
        changed = true;
        result.push_str(&rest[..s]);
        for ch in rep.chars() {
            if ch == '&' {
                result.push_str(&rest[s..e]);
            } else {
                result.push(ch);
            }
        }
        rest = rest[e..].to_string();
        if !global || rest.is_empty() {
            break;
        }
    }
    result.push_str(&rest);
    (result, changed)
}

fn sed(args: &[String]) -> i32 {
    let mut quiet = false;
    let mut script: Option<String> = None;
    let mut files: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-n" => quiet = true,
            "-e" => {
                i += 1;
                if let Some(s) = args.get(i) {
                    let entry = script.get_or_insert_with(String::new);
                    entry.push_str(s);
                    entry.push('\n');
                }
            }
            "-f" => {
                i += 1;
                if let Some(p) = args.get(i) {
                    match read_text(p) {
                        Ok(t) => {
                            let entry = script.get_or_insert_with(String::new);
                            entry.push_str(&t);
                            entry.push('\n');
                        }
                        Err(e) => {
                            eprintln!("sed: {p}: {e}");
                            return 2;
                        }
                    }
                }
            }
            a => {
                if script.is_none() {
                    script = Some(format!("{a}\n"));
                } else {
                    files.push(a.to_string());
                }
            }
        }
        i += 1;
    }
    let Some(script) = script else {
        eprintln!("usage: sed [-n] [-e script] [-f file] [script] [file...]");
        return 2;
    };
    let Some(cmds) = parse_sed(&script) else {
        eprintln!("sed: invalid script");
        return 2;
    };
    if files.is_empty() {
        files.push("-".into());
    }
    for f in &files {
        let text = match read_text(f) {
            Ok(t) => t,
            Err(e) => {
                eprintln!("sed: {f}: {e}");
                return 2;
            }
        };
        let lines: Vec<&str> = if text.ends_with('\n') || text.is_empty() {
            text.lines().collect()
        } else {
            text.split('\n').collect()
        };
        let total = lines.len();
        let mut active = vec![false; cmds.len()];
        let mut quit = false;
        for (idx, line) in lines.iter().enumerate() {
            let no = idx + 1;
            let mut cur = line.to_string();
            let mut deleted = false;
            let mut printed = false;
            for (ci, cmd) in cmds.iter().enumerate() {
                let selected = match (&cmd.start, &cmd.end) {
                    (None, _) => true,
                    (Some(s), None) => addr_matches(s, &cur, no, total),
                    (Some(s), Some(e)) => {
                        if !active[ci] {
                            if addr_matches(s, &cur, no, total) && !addr_matches(e, &cur, no, total) {
                                active[ci] = true;
                                true
                            } else {
                                addr_matches(s, &cur, no, total) && addr_matches(e, &cur, no, total)
                            }
                        } else if addr_matches(e, &cur, no, total) {
                            active[ci] = false;
                            true
                        } else {
                            true
                        }
                    }
                };
                if !selected {
                    continue;
                }
                match &cmd.kind {
                    SedKind::Print => printed = true,
                    SedKind::Delete => {
                        deleted = true;
                        break;
                    }
                    SedKind::Quit => {
                        if !quiet {
                            printed = false;
                            out(&cur);
                        }
                        quit = true;
                        break;
                    }
                    SedKind::Sub(pat, rep, global, pr) => {
                        let (next, changed) = substitute(&cur, pat, rep, *global);
                        cur = next;
                        if *pr && changed {
                            printed = true;
                        }
                    }
                }
            }
            if !deleted && (!quiet || printed) {
                out(&cur);
            }
            if quit {
                break;
            }
        }
    }
    0
}

// -------------------------------------------------------------------- grep

fn grep(args: &[String]) -> i32 {
    let mut extended = false;
    let mut icase = false;
    let mut invert = false;
    let mut numbered = false;
    let mut count = false;
    let mut pattern: Option<String> = None;
    let mut files: Vec<String> = Vec::new();

    for a in args {
        if a.starts_with('-') && a.len() > 1 && pattern.is_none() {
            for c in a.chars().skip(1) {
                match c {
                    'E' => extended = true,
                    'i' => icase = true,
                    'v' => invert = true,
                    'n' => numbered = true,
                    'c' => count = true,
                    _ => {}
                }
            }
        } else if pattern.is_none() {
            pattern = Some(a.clone());
        } else {
            files.push(a.clone());
        }
    }
    let Some(pattern) = pattern else {
        eprintln!("usage: grep [-E] [-i] [-v] [-n] [-c] pattern [file...]");
        return 2;
    };
    let Some(rx) = re::Regex::new(&pattern, extended, icase) else {
        eprintln!("grep: invalid pattern");
        return 2;
    };
    if files.is_empty() {
        files.push("-".into());
    }
    let mut any = false;
    let mut code = 1;
    for f in &files {
        let text = match read_text(f) {
            Ok(t) => t,
            Err(e) => {
                eprintln!("grep: {f}: {e}");
                code = 2;
                continue;
            }
        };
        let mut hits = 0;
        for (i, line) in text.lines().enumerate() {
            let m = rx.find(line).is_some() != invert;
            if m {
                any = true;
                hits += 1;
                if !count {
                    if numbered {
                        out(&format!("{}:{}", i + 1, line));
                    } else if files.len() > 1 {
                        out(&format!("{f}:{line}"));
                    } else {
                        out(line);
                    }
                }
            }
        }
        if count {
            out(&format!("{hits}"));
        }
    }
    if any {
        0
    } else {
        code
    }
}

// ---------------------------------------------------------------------- tr

fn expand_set(s: &str) -> Vec<char> {
    let chars: Vec<char> = s.chars().collect();
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if i + 2 < chars.len() && chars[i + 1] == '-' {
            let from = chars[i];
            let to = chars[i + 2];
            let mut c = from;
            while c <= to {
                out.push(c);
                c = char::from_u32(c as u32 + 1).unwrap_or(to);
                if c == '\0' {
                    break;
                }
            }
            i += 3;
        } else if chars[i] == '[' && (i + 1) < chars.len() {
            // classes :alpha: :digit: :space: :upper: :lower:
            let closes = s[i..].find(":]").map(|p| i + p);
            if let Some(end) = closes {
                let name = &s[i + 2..end];
                match name {
                    "alpha" => out.extend('a'..='z'),
                    "digit" => out.extend('0'..='9'),
                    "upper" => out.extend('A'..='Z'),
                    "lower" => out.extend('a'..='z'),
                    "space" => out.extend([' ', '\t', '\n']),
                    _ => {}
                }
                i = end + 2;
                continue;
            }
            out.push(chars[i]);
            i += 1;
        } else {
            out.push(chars[i]);
            i += 1;
        }
    }
    out
}

fn tr(args: &[String]) -> i32 {
    let mut delete = false;
    let mut squeeze = false;
    let mut sets: Vec<String> = Vec::new();
    for a in args {
        if a.starts_with('-') && a.len() > 1 && sets.is_empty() {
            for c in a.chars().skip(1) {
                match c {
                    'd' => delete = true,
                    's' => squeeze = true,
                    _ => {}
                }
            }
        } else {
            sets.push(a.clone());
        }
    }
    let mut input = String::new();
    if io::stdin().read_to_string(&mut input).is_err() {
        return 1;
    }
    let set1 = expand_set(sets.first().map(|s| s.as_str()).unwrap_or(""));
    let set2 = expand_set(sets.get(1).map(|s| s.as_str()).unwrap_or(""));
    let mut result = String::new();
    let mut last: Option<char> = None;
    for c in input.chars() {
        let mut ch = c;
        if !set1.is_empty() {
            if let Some(pos) = set1.iter().position(|x| *x == c) {
                if delete {
                    continue;
                }
                if !set2.is_empty() {
                    ch = *set2.get(pos).unwrap_or(&set2[set2.len() - 1]);
                }
            }
        }
        if squeeze && set1.contains(&ch) && last == Some(ch) {
            continue;
        }
        last = Some(ch);
        result.push(ch);
    }
    print!("{result}");
    0
}

// --------------------------------------------------------------------- cut

fn parse_list(s: &str) -> Vec<usize> {
    let mut out = Vec::new();
    for part in s.split(',') {
        if let Some((a, b)) = part.split_once('-') {
            let from: usize = a.parse().unwrap_or(1);
            let to: usize = b.parse().unwrap_or(usize::MAX);
            for i in from..=to.min(from + 4096) {
                out.push(i);
            }
        } else if let Ok(n) = part.parse() {
            out.push(n);
        }
    }
    out
}

fn cut(args: &[String]) -> i32 {
    let mut delim = '\t';
    let mut fields: Option<String> = None;
    let mut chars: Option<String> = None;
    let mut files: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        let a = args[i].as_str();
        if a == "-d" {
            i += 1;
            if let Some(d) = args.get(i).and_then(|s| s.chars().next()) {
                delim = d;
            }
        } else if let Some(v) = a.strip_prefix("-d") {
            if let Some(d) = v.chars().next() {
                delim = d;
            }
        } else if a == "-f" {
            i += 1;
            fields = args.get(i).cloned();
        } else if let Some(v) = a.strip_prefix("-f") {
            fields = Some(v.to_string());
        } else if a == "-c" {
            i += 1;
            chars = args.get(i).cloned();
        } else if let Some(v) = a.strip_prefix("-c") {
            chars = Some(v.to_string());
        } else {
            files.push(a.to_string());
        }
        i += 1;
    }
    if files.is_empty() {
        files.push("-".into());
    }
    let field_list = fields.as_deref().map(parse_list);
    let char_list = chars.as_deref().map(parse_list);
    for f in &files {
        let text = match read_text(f) {
            Ok(t) => t,
            Err(e) => {
                eprintln!("cut: {f}: {e}");
                return 2;
            }
        };
        for line in text.lines() {
            if let Some(list) = &char_list {
                let picked: String = line
                    .chars()
                    .enumerate()
                    .filter(|(i, _)| list.contains(&(i + 1)))
                    .map(|(_, c)| c)
                    .collect();
                out(&picked);
            } else if let Some(list) = &field_list {
                let parts: Vec<&str> = line.split(delim).collect();
                let picked: Vec<&str> = parts
                    .iter()
                    .enumerate()
                    .filter(|(i, _)| list.contains(&(i + 1)))
                    .map(|(_, p)| *p)
                    .collect();
                out(&picked.join(&delim.to_string()));
            } else {
                out(line);
            }
        }
    }
    0
}

// ------------------------------------------------------------------- sort

fn sort(args: &[String]) -> i32 {
    let mut reverse = false;
    let mut numeric = false;
    let mut unique = false;
    let mut files: Vec<String> = Vec::new();
    for a in args {
        if a.starts_with('-') && a.len() > 1 {
            for c in a.chars().skip(1) {
                match c {
                    'r' => reverse = true,
                    'n' => numeric = true,
                    'u' => unique = true,
                    _ => {}
                }
            }
        } else {
            files.push(a.clone());
        }
    }
    if files.is_empty() {
        files.push("-".into());
    }
    let mut lines: Vec<String> = Vec::new();
    for f in &files {
        match read_text(f) {
            Ok(t) => lines.extend(t.lines().map(|l| l.to_string())),
            Err(e) => {
                eprintln!("sort: {f}: {e}");
                return 2;
            }
        }
    }
    if numeric {
        lines.sort_by(|a, b| {
            let x: f64 = a.trim().parse().unwrap_or(0.0);
            let y: f64 = b.trim().parse().unwrap_or(0.0);
            x.partial_cmp(&y).unwrap_or(std::cmp::Ordering::Equal)
        });
    } else {
        lines.sort();
    }
    if reverse {
        lines.reverse();
    }
    if unique {
        lines.dedup();
    }
    for l in lines {
        out(&l);
    }
    0
}

fn uniq(args: &[String]) -> i32 {
    let mut count = false;
    let mut only_dup = false;
    let mut only_unique = false;
    let mut files: Vec<String> = Vec::new();
    for a in args {
        match a.as_str() {
            "-c" => count = true,
            "-d" => only_dup = true,
            "-u" => only_unique = true,
            other => files.push(other.to_string()),
        }
    }
    if files.is_empty() {
        files.push("-".into());
    }
    let text = match read_text(&files[0]) {
        Ok(t) => t,
        Err(e) => {
            eprintln!("uniq: {}: {e}", files[0]);
            return 2;
        }
    };
    let lines: Vec<&str> = text.lines().collect();
    let mut i = 0;
    while i < lines.len() {
        let mut j = i + 1;
        while j < lines.len() && lines[j] == lines[i] {
            j += 1;
        }
        let n = j - i;
        if only_dup && n < 2 {
            i = j;
            continue;
        }
        if only_unique && n > 1 {
            i = j;
            continue;
        }
        if count {
            out(&format!("{n} {}", lines[i]));
        } else {
            out(lines[i]);
        }
        i = j;
    }
    0
}

fn tee(args: &[String]) -> i32 {
    let mut append = false;
    let mut files: Vec<String> = Vec::new();
    for a in args {
        if a == "-a" {
            append = true;
        } else {
            files.push(a.clone());
        }
    }
    let mut data = Vec::new();
    if io::stdin().read_to_end(&mut data).is_err() {
        return 1;
    }
    let _ = io::stdout().write_all(&data);
    for f in files {
        let mut opts = fs::OpenOptions::new();
        opts.create(true).write(true);
        if append {
            opts.append(true);
        } else {
            opts.truncate(true);
        }
        match opts.open(&f) {
            Ok(mut file) => {
                let _ = file.write_all(&data);
            }
            Err(e) => {
                eprintln!("tee: {f}: {e}");
                return 1;
            }
        }
    }
    0
}

fn basename(args: &[String]) -> i32 {
    let Some(path) = args.first() else {
        eprintln!("usage: basename path [suffix]");
        return 2;
    };
    let mut name = Path::new(path)
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| path.clone());
    if let Some(suffix) = args.get(1) {
        if let Some(stripped) = name.strip_suffix(suffix.as_str()) {
            if !stripped.is_empty() {
                name = stripped.to_string();
            }
        }
    }
    out(&name);
    0
}

fn dirname(args: &[String]) -> i32 {
    let Some(path) = args.first() else {
        eprintln!("usage: dirname path");
        return 2;
    };
    let p = Path::new(path);
    let dir = p
        .parent()
        .map(|d| d.to_string_lossy().into_owned())
        .unwrap_or_else(|| ".".to_string());
    out(&if dir.is_empty() { ".".to_string() } else { dir });
    0
}

// -------------------------------------------------------------------- expr

fn expr(args: &[String]) -> i32 {
    if args.is_empty() {
        return 2;
    }
    let joined = args.join(" ");
    match eval_expr(&joined) {
        Some((value, _)) => {
            out(&value);
            if value == "0" || value.is_empty() {
                1
            } else {
                0
            }
        }
        None => {
            eprintln!("expr: syntax error");
            3
        }
    }
}

fn eval_expr(s: &str) -> Option<(String, usize)> {
    let toks: Vec<&str> = s.split_whitespace().collect();
    let (v, used) = eval_tokens(&toks, 0)?;
    Some((v, used))
}

fn eval_tokens(t: &[&str], pos: usize) -> Option<(String, usize)> {
    if pos >= t.len() {
        return None;
    }
    // length
    if t[pos] == "length" && pos + 1 < t.len() {
        return Some((t[pos + 1].chars().count().to_string(), pos + 2));
    }
    let (mut acc, mut p) = (t[pos].to_string(), pos + 1);
    while p + 1 < t.len() {
        let op = t[p];
        let rhs = t[p + 1];
        let (a, b) = (acc.parse::<i64>().ok(), rhs.parse::<i64>().ok());
        acc = match op {
            "+" => (a? + b?).to_string(),
            "-" => (a? - b?).to_string(),
            "*" => (a? * b?).to_string(),
            "/" => {
                let d = b?;
                if d == 0 {
                    return None;
                }
                (a? / d).to_string()
            }
            "%" => {
                let d = b?;
                if d == 0 {
                    return None;
                }
                (a? % d).to_string()
            }
            "=" => ((acc == rhs) as i64).to_string(),
            "!=" => ((acc != rhs) as i64).to_string(),
            "<" => ((a? < b?) as i64).to_string(),
            ">" => ((a? > b?) as i64).to_string(),
            "<=" => ((a? <= b?) as i64).to_string(),
            ">=" => ((a? >= b?) as i64).to_string(),
            _ => return Some((acc, p)),
        };
        p += 2;
    }
    Some((acc, p))
}

// -------------------------------------------------------------------- find

fn find(args: &[String]) -> i32 {
    let mut paths: Vec<String> = Vec::new();
    let mut name_pat: Option<String> = None;
    let mut type_filter: Option<char> = None;
    let mut maxdepth: Option<usize> = None;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-name" => {
                i += 1;
                name_pat = args.get(i).cloned();
            }
            "-type" => {
                i += 1;
                type_filter = args.get(i).and_then(|s| s.chars().next());
            }
            "-maxdepth" => {
                i += 1;
                maxdepth = args.get(i).and_then(|s| s.parse().ok());
            }
            "-print" => {}
            other => paths.push(other.to_string()),
        }
        i += 1;
    }
    if paths.is_empty() {
        paths.push(".".into());
    }
    let mut code = 0;
    for root in paths {
        walk(
            Path::new(&root),
            0,
            maxdepth,
            name_pat.as_deref(),
            type_filter,
            &mut code,
        );
    }
    code
}

fn walk(
    p: &Path,
    depth: usize,
    maxdepth: Option<usize>,
    name_pat: Option<&str>,
    type_filter: Option<char>,
    code: &mut i32,
) {
    let display = p.to_string_lossy().into_owned();
    let matches_name = match name_pat {
        Some(pat) => crate::sh::expand::wildcard(pat, &p.file_name().unwrap_or_default().to_string_lossy()),
        None => true,
    };
    let md = fs::symlink_metadata(p);
    let is_dir = md.as_ref().map(|m| m.is_dir()).unwrap_or(false);
    let matches_type = match type_filter {
        Some('f') => !is_dir,
        Some('d') => is_dir,
        _ => true,
    };
    if matches_name && matches_type {
        out(&display);
    }
    if !is_dir {
        return;
    }
    if let Some(md) = maxdepth {
        if depth >= md {
            return;
        }
    }
    match fs::read_dir(p) {
        Ok(rd) => {
            let mut entries: Vec<_> = rd.flatten().map(|e| e.path()).collect();
            entries.sort();
            for e in entries {
                walk(&e, depth + 1, maxdepth, name_pat, type_filter, code);
            }
        }
        Err(e) => {
            eprintln!("find: {display}: {e}");
            *code = 1;
        }
    }
}

// ------------------------------------------------------------------- xargs

fn xargs(args: &[String]) -> i32 {
    let mut max_args: Option<usize> = None;
    let mut cmd: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-n" => {
                i += 1;
                max_args = args.get(i).and_then(|s| s.parse().ok());
            }
            other => {
                cmd.push(other.to_string());
                if cmd.len() == 1 {
                    // rest is fixed arguments plus the input
                }
            }
        }
        i += 1;
    }
    if cmd.is_empty() {
        cmd.push("echo".into());
    }
    let mut input = String::new();
    if io::stdin().read_to_string(&mut input).is_err() {
        return 1;
    }
    let words: Vec<String> = input
        .split_whitespace()
        .map(|s| s.to_string())
        .collect();
    if words.is_empty() {
        return 0;
    }
    let chunk = max_args.unwrap_or_else(|| words.len().max(1));
    let mut status = 0;
    for group in words.chunks(chunk) {
        let mut argv = cmd.clone();
        argv.extend(group.iter().cloned());
        let mut c = std::process::Command::new(&argv[0]);
        c.args(&argv[1..]);
        match c.status() {
            Ok(s) => status = s.code().unwrap_or(0),
            Err(e) => {
                eprintln!("xargs: {}: {e}", argv[0]);
                return 127;
            }
        }
    }
    status
}

// ------------------------------------------------------------ comm / paste

fn comm(args: &[String]) -> i32 {
    let files: Vec<&String> = args.iter().filter(|a| !a.starts_with('-')).collect();
    if files.len() < 2 {
        eprintln!("usage: comm file1 file2");
        return 2;
    }
    let Ok(a) = read_text(files[0]) else { return 2 };
    let Ok(b) = read_text(files[1]) else { return 2 };
    let mut ai = a.lines().peekable();
    let mut bi = b.lines().peekable();
    loop {
        match (ai.peek(), bi.peek()) {
            (Some(x), Some(y)) => match x.cmp(y) {
                std::cmp::Ordering::Less => {
                    out(x);
                    ai.next();
                }
                std::cmp::Ordering::Greater => {
                    out(&format!("\t{y}"));
                    bi.next();
                }
                std::cmp::Ordering::Equal => {
                    out(&format!("\t\t{x}"));
                    ai.next();
                    bi.next();
                }
            },
            (Some(x), None) => {
                out(x);
                ai.next();
            }
            (None, Some(y)) => {
                out(&format!("\t{y}"));
                bi.next();
            }
            (None, None) => break,
        }
    }
    0
}

fn paste(args: &[String]) -> i32 {
    let mut serial = false;
    let mut delim = '\t';
    let mut files: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        let a = args[i].as_str();
        if a == "-s" {
            serial = true;
        } else if a == "-d" {
            i += 1;
            if let Some(d) = args.get(i).and_then(|s| s.chars().next()) {
                delim = d;
            }
        } else if let Some(v) = a.strip_prefix("-d") {
            if let Some(d) = v.chars().next() {
                delim = d;
            }
        } else {
            files.push(a.to_string());
        }
        i += 1;
    }
    if files.is_empty() {
        files.push("-".into());
    }
    if serial {
        for f in &files {
            if let Ok(t) = read_text(f) {
                let joined: Vec<&str> = t.lines().collect();
                out(&joined.join(&delim.to_string()));
            }
        }
        return 0;
    }
    let contents: Vec<Vec<String>> = files
        .iter()
        .map(|f| {
            read_text(f)
                .map(|t| t.lines().map(|l| l.to_string()).collect())
                .unwrap_or_default()
        })
        .collect();
    let max = contents.iter().map(|c| c.len()).max().unwrap_or(0);
    for row in 0..max {
        let line: Vec<String> = contents
            .iter()
            .map(|c| c.get(row).cloned().unwrap_or_default())
            .collect();
        out(&line.join(&delim.to_string()));
    }
    0
}

fn fold(args: &[String]) -> i32 {
    let mut width = 80usize;
    let mut files: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-w" => {
                i += 1;
                width = args.get(i).and_then(|s| s.parse().ok()).unwrap_or(80);
            }
            a => files.push(a.to_string()),
        }
        i += 1;
    }
    if files.is_empty() {
        files.push("-".into());
    }
    for f in &files {
        if let Ok(t) = read_text(f) {
            for line in t.lines() {
                let chars: Vec<char> = line.chars().collect();
                for chunk in chars.chunks(width.max(1)) {
                    out(&chunk.iter().collect::<String>());
                }
            }
        }
    }
    0
}

fn split(args: &[String]) -> i32 {
    let mut lines = 1000usize;
    let mut files: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-l" => {
                i += 1;
                lines = args.get(i).and_then(|s| s.parse().ok()).unwrap_or(1000);
            }
            a => files.push(a.to_string()),
        }
        i += 1;
    }
    let prefix = files.get(1).cloned().unwrap_or_else(|| "x".to_string());
    let input = match read_text(files.first().map(|s| s.as_str()).unwrap_or("-")) {
        Ok(t) => t,
        Err(e) => {
            eprintln!("split: {e}");
            return 1;
        }
    };
    let all: Vec<&str> = input.lines().collect();
    let mut n = 0;
    for chunk in all.chunks(lines.max(1)) {
        let name = format!("{prefix}{:02}", n);
        if let Err(e) = fs::write(&name, chunk.join("\n") + "\n") {
            eprintln!("split: {name}: {e}");
            return 1;
        }
        n += 1;
    }
    0
}

// ------------------------------------------------------------ misc system

fn od(args: &[String]) -> i32 {
    let mut hex = false;
    let mut address = true;
    let mut files: Vec<String> = Vec::new();
    let mut skip_next = false;
    for a in args {
        if skip_next {
            skip_next = false;
            continue;
        }
        if a == "-An" {
            address = false;
        } else if a == "-A" {
            address = false;
            skip_next = true;
        } else if let Some(v) = a.strip_prefix("-A") {
            address = v != "n";
        } else if a.starts_with('-') {
            if a.contains("tx") || a.contains("x") {
                hex = true;
            }
        } else {
            files.push(a.clone());
        }
    }
    if files.is_empty() {
        files.push("-".into());
    }
    let data = match read_input(&files[0]) {
        Ok(d) => d,
        Err(e) => {
            eprintln!("od: {}", e);
            return 1;
        }
    };
    for (i, chunk) in data.chunks(16).enumerate() {
        let mut line = if address {
            format!("{:07o}", i * 16)
        } else {
            String::new()
        };
        for b in chunk {
            if hex {
                line.push_str(&format!(" {b:02x}"));
            } else {
                line.push_str(&format!(" {b:03o}"));
            }
        }
        out(&line);
    }
    if address {
        out(&format!("{:07o}", data.len()));
    }
    0
}

fn chown(args: &[String], group_only: bool) -> i32 {
    let mut files: Vec<String> = Vec::new();
    let mut spec: Option<String> = None;
    for a in args {
        if a == "-R" {
            continue;
        }
        let _ = a;
        if spec.is_none() {
            spec = Some(a.clone());
        } else {
            files.push(a.clone());
        }
    }
    let Some(spec) = spec else {
        eprintln!("usage: chown owner[:group] file...");
        return 2;
    };
    let (user, group) = match spec.split_once(':') {
        Some((u, g)) => (u.to_string(), g.to_string()),
        None => {
            if group_only {
                (String::new(), spec.clone())
            } else {
                (spec.clone(), String::new())
            }
        }
    };
    let uid = if user.is_empty() {
        u32::MAX
    } else {
        lookup_id(&user, "/etc/passwd").unwrap_or_else(|| user.parse().unwrap_or(u32::MAX))
    };
    let gid = if group.is_empty() {
        u32::MAX
    } else {
        lookup_id(&group, "/etc/group").unwrap_or_else(|| group.parse().unwrap_or(u32::MAX))
    };
    let mut code = 0;
    for f in files {
        let Ok(c) = CString::new(f.clone()) else {
            code = 1;
            continue;
        };
        if unsafe { libc::chown(c.as_ptr(), uid, gid) } != 0 {
            eprintln!("chown: {f}: {}", io::Error::last_os_error());
            code = 1;
        }
    }
    code
}

fn lookup_id(name: &str, db: &str) -> Option<u32> {
    let text = fs::read_to_string(db).ok()?;
    for line in text.lines() {
        let parts: Vec<&str> = line.split(':').collect();
        if parts.first() == Some(&name) {
            return parts.get(2).and_then(|s| s.parse().ok());
        }
    }
    None
}

fn tty(_args: &[String]) -> i32 {
    if unsafe { libc::isatty(0) } == 1 {
        let name = unsafe { libc::ttyname(0) };
        if !name.is_null() {
            let s = unsafe { std::ffi::CStr::from_ptr(name) };
            out(&s.to_string_lossy());
            return 0;
        }
    }
    out("not a tty");
    1
}

fn nohup(args: &[String]) -> i32 {
    if args.is_empty() {
        eprintln!("usage: nohup command [args]");
        return 2;
    }
    unsafe { libc::signal(libc::SIGHUP, libc::SIG_IGN) };
    let err = std::process::Command::new(&args[0]).args(&args[1..]).status();
    match err {
        Ok(s) => s.code().unwrap_or(0),
        Err(e) => {
            eprintln!("nohup: {}: {e}", args[0]);
            127
        }
    }
}

fn mkfifo(args: &[String]) -> i32 {
    let mut code = 0;
    for f in args {
        if f.starts_with('-') {
            continue;
        }
        let Ok(c) = CString::new(f.clone()) else {
            code = 1;
            continue;
        };
        if unsafe { libc::mkfifo(c.as_ptr(), 0o644) } != 0 {
            eprintln!("mkfifo: {f}: {}", io::Error::last_os_error());
            code = 1;
        }
    }
    code
}

fn unlink(args: &[String]) -> i32 {
    let Some(f) = args.first() else {
        eprintln!("usage: unlink file");
        return 2;
    };
    match fs::remove_file(f) {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("unlink: {f}: {e}");
            1
        }
    }
}

fn df(_args: &[String]) -> i32 {
    out("Filesystem     1K-blocks    Used Available Capacity Mounted on");
    let mounts = fs::read_to_string("/proc/mounts").unwrap_or_default();
    for line in mounts.lines() {
        let parts: Vec<&str> = line.split_whitespace().collect();
        if parts.len() < 2 {
            continue;
        }
        let (dev, mp) = (parts[0], parts[1]);
        let Ok(c) = CString::new(mp) else { continue };
        let mut st: libc::statvfs = unsafe { std::mem::zeroed() };
        if unsafe { libc::statvfs(c.as_ptr(), &mut st) } != 0 {
            continue;
        }
        let bs = st.f_bsize as u64;
        let total = st.f_blocks as u64 * bs / 1024;
        let free = st.f_bavail as u64 * bs / 1024;
        let used = total.saturating_sub(free);
        let cap = if total > 0 { used * 100 / total } else { 0 };
        out(&format!(
            "{dev:<14} {total:>10} {used:>7} {free:>9} {cap:>7}% {mp}"
        ));
    }
    0
}

fn cksum(args: &[String]) -> i32 {
    let mut files: Vec<String> = args
        .iter()
        .filter(|a| !a.starts_with('-'))
        .cloned()
        .collect();
    if files.is_empty() {
        files.push("-".into());
    }
    for f in files {
        let data = match read_input(&f) {
            Ok(d) => d,
            Err(e) => {
                eprintln!("cksum: {f}: {e}");
                return 1;
            }
        };
        let mut crc: u32 = 0;
        for b in &data {
            crc ^= (*b as u32) << 24;
            for _ in 0..8 {
                crc = if crc & 0x8000_0000 != 0 {
                    (crc << 1) ^ 0x04C1_1DB7
                } else {
                    crc << 1
                };
            }
        }
        let mut len = data.len() as u64;
        while len != 0 {
            crc ^= (len as u32) << 24;
            for _ in 0..8 {
                crc = if crc & 0x8000_0000 != 0 {
                    (crc << 1) ^ 0x04C1_1DB7
                } else {
                    crc << 1
                };
            }
            len >>= 8;
        }
        let crc = !crc;
        if f == "-" {
            out(&format!("{crc} {}", data.len()));
        } else {
            out(&format!("{crc} {} {f}", data.len()));
        }
    }
    0
}

fn cmp(args: &[String]) -> i32 {
    let files: Vec<&String> = args.iter().filter(|a| !a.starts_with('-')).collect();
    if files.len() < 2 {
        eprintln!("usage: cmp file1 file2");
        return 2;
    }
    let Ok(a) = read_input(files[0]) else { return 2 };
    let Ok(b) = read_input(files[1]) else { return 2 };
    for (i, (x, y)) in a.iter().zip(b.iter()).enumerate() {
        if x != y {
            out(&format!(
                "{} {} differ: char {}, line {}",
                files[0],
                files[1],
                i + 1,
                a[..i].iter().filter(|c| **c == b'\n').count() + 1
            ));
            return 1;
        }
    }
    if a.len() != b.len() {
        out(&format!(
            "cmp: EOF on {} after byte {}",
            if a.len() < b.len() { files[0] } else { files[1] },
            a.len().min(b.len())
        ));
        return 1;
    }
    0
}

fn logname(_args: &[String]) -> i32 {
    out(&std::env::var("LOGNAME").unwrap_or_else(|_| "root".into()));
    0
}
