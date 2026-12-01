//! POSIX-style shell: state, entry point and builtins.

pub mod ast;
pub mod exec;
pub mod expand;
pub mod lexer;
pub mod parser;

use ast::*;
use std::collections::{HashMap, HashSet};
use std::io::{IsTerminal, Read, Write};
use std::rc::Rc;
use std::sync::atomic::{AtomicI32, Ordering};

static SIGNAL: AtomicI32 = AtomicI32::new(0);

extern "C" fn on_signal(sig: libc::c_int) {
    SIGNAL.store(sig, Ordering::SeqCst);
}

pub fn take_signal() -> i32 {
    SIGNAL.swap(0, Ordering::SeqCst)
}

#[derive(Default, Clone, Copy)]
pub struct Opts {
    pub errexit: bool,
    pub nounset: bool,
    pub xtrace: bool,
}

pub struct Shell {
    pub vars: HashMap<String, String>,
    pub exported: HashSet<String>,
    pub funcs: HashMap<String, Rc<Cmd>>,
    pub positional: Vec<String>,
    pub status: i32,
    pub opts: Opts,
    pub traps: HashMap<i32, String>,
    /// Here-document bodies: (text, expand).
    pub heres: Vec<(String, bool)>,
    pub interactive: bool,
    pub exit_requested: bool,
    pub exit_code: i32,
    pub break_level: u32,
    pub continue_level: u32,
    pub return_requested: bool,
    optind: usize,
    optoffset: usize,
}

const BUILTINS: &[&str] = &[
    ":", ".", "break", "cd", "command", "continue", "echo", "eval", "exec", "exit", "export",
    "false", "getopts", "jobs", "kill", "printf", "pwd", "read", "return", "set", "shift", "test",
    "[", "trap", "true", "type", "umask", "unset", "wait",
];

impl Shell {
    pub fn new(interactive: bool) -> Shell {
        let mut vars = HashMap::new();
        for (k, v) in std::env::vars() {
            vars.insert(k, v);
        }
        let path = vars
            .get("PATH")
            .cloned()
            .unwrap_or_else(|| "/bin:/usr/bin:/sbin:/usr/sbin".to_string());
        vars.insert("PATH".into(), path.clone());
        std::env::set_var("PATH", path);
        if !vars.contains_key("IFS") {
            vars.insert("IFS".into(), " \t\n".into());
        }
        vars.insert("0".into(), "sh".into());
        if interactive {
            if unsafe { libc::geteuid() } == 0 {
                vars.entry("PS1".into()).or_insert_with(|| "# ".into());
            } else {
                vars.entry("PS1".into()).or_insert_with(|| "$ ".into());
            }
            vars.entry("PS2".into()).or_insert_with(|| "> ".into());
        }
        Shell {
            vars,
            exported: std::env::vars().map(|(k, _)| k).collect(),
            funcs: HashMap::new(),
            positional: Vec::new(),
            status: 0,
            opts: Opts::default(),
            traps: HashMap::new(),
            heres: Vec::new(),
            interactive,
            exit_requested: false,
            exit_code: 0,
            break_level: 0,
            continue_level: 0,
            return_requested: false,
            optind: 1,
            optoffset: 0,
        }
    }

    pub fn var_str(&self, name: &str) -> String {
        self.vars.get(name).cloned().unwrap_or_default()
    }

    pub fn set_var(&mut self, name: &str, value: String) {
        if self.exported.contains(name) {
            std::env::set_var(name, &value);
        }
        self.vars.insert(name.to_string(), value);
    }

    fn unset_var(&mut self, name: &str) {
        self.vars.remove(name);
        self.exported.remove(name);
        std::env::remove_var(name);
    }

    pub fn is_builtin(&self, name: &str) -> bool {
        BUILTINS.contains(&name)
    }

    fn install_signals(&self) {
        unsafe {
            let mut sa: libc::sigaction = std::mem::zeroed();
            sa.sa_sigaction = on_signal as usize;
            libc::sigemptyset(&mut sa.sa_mask);
            sa.sa_flags = 0; // no SA_RESTART: read() must return EINTR
            for sig in [libc::SIGINT, libc::SIGTERM, libc::SIGHUP, libc::SIGQUIT] {
                libc::sigaction(sig, &sa, std::ptr::null_mut());
            }
        }
    }

    // ------------------------------------------------------------ evaluation

    pub fn run_source(&mut self, src: &str) -> bool {
        let (toks, heres, incomplete) = lexer::Lexer::new(src).tokenize();
        self.heres = heres;
        if incomplete {
            eprintln!("sh: syntax error: unexpected end of file");
            self.status = 2;
            return false;
        }
        let mut p = parser::Parser::new(toks);
        match p.parse_program() {
            Ok(list) => {
                self.run_program(&list);
                true
            }
            Err(parser::ParseError::Incomplete) => {
                eprintln!("sh: syntax error: unexpected end of file");
                self.status = 2;
                false
            }
            Err(parser::ParseError::Syntax(m)) => {
                eprintln!("sh: syntax error: {m}");
                self.status = 2;
                false
            }
        }
    }

    fn repl(&mut self) -> i32 {
        self.install_signals();
        let mut buf = String::new();
        loop {
            self.check_traps();
            let prompt = if buf.is_empty() {
                self.var_str("PS1")
            } else {
                self.var_str("PS2")
            };
            print!("{prompt}");
            let _ = std::io::stdout().flush();
            // Read a raw line: a dumb terminal or the console may send CR
            // instead of NL, and both end the line.
            let Some(line) = read_repl_line() else {
                println!();
                break;
            };
            buf.push_str(&line);
            let (toks, heres, incomplete) = lexer::Lexer::new(&buf).tokenize();
            if incomplete {
                continue;
            }
            let mut p = parser::Parser::new(toks);
            match p.parse_program() {
                Ok(list) => {
                    self.heres = heres;
                    self.run_program(&list);
                    buf.clear();
                }
                Err(parser::ParseError::Incomplete) => continue,
                Err(parser::ParseError::Syntax(m)) => {
                    eprintln!("sh: syntax error: {m}");
                    buf.clear();
                    self.status = 2;
                }
            }
            if self.exit_requested {
                break;
            }
        }
        self.run_exit_trap();
        if self.exit_requested {
            self.exit_code
        } else {
            self.status
        }
    }

    // -------------------------------------------------------------- builtins

    pub fn builtin(&mut self, name: &str, args: &[String]) -> Option<i32> {
        let code = match name {
            ":" | "true" => 0,
            "false" => 1,
            "cd" => self.bi_cd(args),
            "pwd" => {
                let physical = args.iter().any(|a| a == "-P");
                let dir = if physical {
                    std::fs::canonicalize(".")
                        .map(|p| p.to_string_lossy().into_owned())
                        .unwrap_or_default()
                } else {
                    std::env::current_dir()
                        .map(|p| p.to_string_lossy().into_owned())
                        .unwrap_or_default()
                };
                println!("{dir}");
                0
            }
            "echo" => {
                let mut start = 0;
                let mut newline = true;
                if args.first().map(|s| s.as_str()) == Some("-n") {
                    newline = false;
                    start = 1;
                }
                let text = args[start..].join(" ");
                if newline {
                    println!("{text}");
                } else {
                    print!("{text}");
                    let _ = std::io::stdout().flush();
                }
                0
            }
            "export" => {
                for a in args {
                    if let Some((k, v)) = a.split_once('=') {
                        self.exported.insert(k.to_string());
                        self.set_var(k, v.to_string());
                        std::env::set_var(k, v);
                    } else {
                        self.exported.insert(a.clone());
                        let v = self.var_str(a);
                        std::env::set_var(a, v);
                    }
                }
                0
            }
            "unset" => {
                let funcs = args.first().map(|s| s.as_str()) == Some("-f");
                for a in args {
                    if a.starts_with('-') {
                        continue;
                    }
                    if funcs {
                        self.funcs.remove(a);
                    } else {
                        self.unset_var(a);
                    }
                }
                0
            }
            "set" => self.bi_set(args),
            "shift" => {
                let n: usize = args
                    .first()
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1);
                if n > self.positional.len() {
                    return Some(1);
                }
                self.positional.drain(0..n);
                0
            }
            "exit" => {
                let code = args
                    .first()
                    .and_then(|s| s.parse::<i32>().ok())
                    .unwrap_or(self.status);
                self.exit_code = code;
                self.exit_requested = true;
                code
            }
            "return" => {
                let code = args
                    .first()
                    .and_then(|s| s.parse::<i32>().ok())
                    .unwrap_or(self.status);
                self.return_requested = true;
                code
            }
            "break" => {
                let n: u32 = args.first().and_then(|s| s.parse().ok()).unwrap_or(1);
                self.break_level = n;
                0
            }
            "continue" => {
                let n: u32 = args.first().and_then(|s| s.parse().ok()).unwrap_or(1);
                self.continue_level = n;
                0
            }
            "read" => self.bi_read(args),
            "eval" => {
                let src = args.join(" ");
                self.run_source(&src);
                self.status
            }
            "exec" => {
                if args.is_empty() {
                    0
                } else {
                    let cstrings: Vec<std::ffi::CString> = args
                        .iter()
                        .map(|a| std::ffi::CString::new(a.as_str()).unwrap_or_default())
                        .collect();
                    let mut ptrs: Vec<*const libc::c_char> =
                        cstrings.iter().map(|c| c.as_ptr()).collect();
                    ptrs.push(std::ptr::null());
                    unsafe { libc::execvp(cstrings[0].as_ptr(), ptrs.as_ptr()) };
                    eprintln!("sh: exec: {}", std::io::Error::last_os_error());
                    127
                }
            }
            "." => {
                let Some(path) = args.first() else {
                    return Some(2);
                };
                match std::fs::read_to_string(path) {
                    Ok(text) => {
                        self.run_source(&text);
                        self.status
                    }
                    Err(e) => {
                        eprintln!("sh: . {path}: {e}");
                        1
                    }
                }
            }
            "test" | "[" => crate::cmd::test_applet(&args.to_vec(), name == "["),
            "printf" => crate::cmd::printf_applet(args),
            "trap" => self.bi_trap(args),
            "wait" => {
                loop {
                    let mut raw: libc::c_int = 0;
                    let rc = unsafe { libc::waitpid(-1, &mut raw, 0) };
                    if rc <= 0 {
                        break;
                    }
                }
                0
            }
            "umask" => {
                if let Some(v) = args.first() {
                    let mask = u32::from_str_radix(v, 8).unwrap_or(0o022);
                    let old = unsafe { libc::umask(mask as libc::mode_t) };
                    println!("{:04o}", old);
                } else {
                    let old = unsafe { libc::umask(0o022) };
                    unsafe { libc::umask(old) };
                    println!("{:04o}", old);
                }
                0
            }
            "type" => {
                let mut code = 0;
                for a in args {
                    if self.is_builtin(a) {
                        println!("{a} is a shell builtin");
                    } else if self.funcs.contains_key(a) {
                        println!("{a} is a shell function");
                    } else if let Some(p) = which(a) {
                        println!("{a} is {p}");
                    } else {
                        eprintln!("type: {a}: not found");
                        code = 1;
                    }
                }
                code
            }
            "command" => {
                if args.first().map(|s| s.as_str()) == Some("-v") {
                    let mut code = 0;
                    for a in &args[1..] {
                        if self.is_builtin(a) {
                            println!("{a}");
                        } else if let Some(p) = which(a) {
                            println!("{p}");
                        } else {
                            code = 1;
                        }
                    }
                    code
                } else if args.is_empty() {
                    0
                } else {
                    let argv: Vec<String> = args.to_vec();
                    self.spawn_public(&argv)
                }
            }
            "getopts" => self.bi_getopts(args),
            "jobs" => 0,
            "kill" => crate::cmd::dispatch("kill", args).unwrap_or(127),
            _ => return None,
        };
        Some(code)
    }

    pub fn spawn_public(&mut self, argv: &[String]) -> i32 {
        match unsafe { libc::fork() } {
            -1 => 1,
            0 => {
                self.reset_signals();
                let cstrings: Vec<std::ffi::CString> = argv
                    .iter()
                    .map(|a| std::ffi::CString::new(a.as_str()).unwrap_or_default())
                    .collect();
                let mut ptrs: Vec<*const libc::c_char> =
                    cstrings.iter().map(|c| c.as_ptr()).collect();
                ptrs.push(std::ptr::null());
                unsafe { libc::execvp(cstrings[0].as_ptr(), ptrs.as_ptr()) };
                eprintln!("sh: {}: {}", argv[0], std::io::Error::last_os_error());
                unsafe { libc::_exit(127) }
            }
            pid => self.wait_pid(pid),
        }
    }

    fn bi_cd(&mut self, args: &[String]) -> i32 {
        let target = match args.iter().find(|a| !a.starts_with('-')) {
            Some(p) => p.clone(),
            None => self.var_str("HOME"),
        };
        let target = if target == "-" {
            self.var_str("OLDPWD")
        } else {
            target
        };
        if target.is_empty() {
            return 1;
        }
        let old = std::env::current_dir()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default();
        match std::env::set_current_dir(&target) {
            Ok(()) => {
                let new = std::env::current_dir()
                    .map(|p| p.to_string_lossy().into_owned())
                    .unwrap_or_default();
                self.set_var("OLDPWD", old);
                self.set_var("PWD", new);
                0
            }
            Err(e) => {
                eprintln!("cd: {target}: {e}");
                2
            }
        }
    }

    fn bi_set(&mut self, args: &[String]) -> i32 {
        if args.is_empty() {
            let mut names: Vec<&String> = self.vars.keys().collect();
            names.sort();
            for n in names {
                if n.starts_with('0') && n.len() == 1 {
                    continue;
                }
                println!("{n}={}", self.vars[n]);
            }
            return 0;
        }
        let mut positional: Option<Vec<String>> = None;
        let mut i = 0;
        while i < args.len() {
            let a = &args[i];
            if a == "--" {
                positional = Some(args[i + 1..].to_vec());
                break;
            } else if a.starts_with('-') || a.starts_with('+') {
                let on = a.starts_with('-');
                for c in a.chars().skip(1) {
                    match c {
                        'e' => self.opts.errexit = on,
                        'u' => self.opts.nounset = on,
                        'x' => self.opts.xtrace = on,
                        'f' | 'n' | 'v' => {}
                        _ => {}
                    }
                }
            } else {
                positional = Some(args[i..].to_vec());
                break;
            }
            i += 1;
        }
        if let Some(p) = positional {
            self.positional = p;
        }
        0
    }

    fn bi_read(&mut self, args: &[String]) -> i32 {
        let mut raw = false;
        let mut names: Vec<String> = Vec::new();
        for a in args {
            if a == "-r" {
                raw = true;
            } else {
                names.push(a.clone());
            }
        }
        if names.is_empty() {
            names.push("REPLY".into());
        }
        let mut line = String::new();
        let mut byte = [0u8; 1];
        let mut eof = false;
        let stdin = std::io::stdin();
        let mut handle = stdin.lock();
        loop {
            match handle.read(&mut byte) {
                Ok(0) => {
                    eof = true;
                    break;
                }
                Ok(_) => {
                    if byte[0] == b'\n' {
                        break;
                    }
                    if !raw && byte[0] == b'\\' {
                        let mut next = [0u8; 1];
                        if handle.read(&mut next).ok() == Some(1) {
                            if next[0] != b'\n' {
                                line.push(next[0] as char);
                            }
                        }
                        continue;
                    }
                    line.push(byte[0] as char);
                }
                Err(_) => break,
            }
        }
        let ifs = self.var_str("IFS");
        let mut rest = line.as_str();
        let mut parts: Vec<String> = Vec::new();
        for (idx, name) in names.iter().enumerate() {
            if idx + 1 == names.len() {
                parts.push(rest.trim_end().to_string());
                break;
            }
            let trimmed = rest.trim_start_matches(|c| ifs.contains(c));
            match trimmed.find(|c| ifs.contains(c)) {
                Some(pos) => {
                    parts.push(trimmed[..pos].to_string());
                    rest = &trimmed[pos..];
                }
                None => {
                    parts.push(trimmed.to_string());
                    rest = "";
                }
            }
            let _ = name;
        }
        for (name, value) in names.iter().zip(parts) {
            self.set_var(name, value);
        }
        // POSIX: read returns a non-zero status at end of file without data.
        if eof && line.is_empty() {
            1
        } else {
            0
        }
    }

    fn bi_trap(&mut self, args: &[String]) -> i32 {
        if args.is_empty() {
            let mut keys: Vec<&i32> = self.traps.keys().collect();
            keys.sort();
            for k in keys {
                println!("trap -- '{}' {}", self.traps[k], k);
            }
            return 0;
        }
        let action = args[0].clone();
        for sig in &args[1..] {
            let n = match sig.as_str() {
                "0" | "EXIT" => 0,
                "HUP" => libc::SIGHUP,
                "INT" => libc::SIGINT,
                "QUIT" => libc::SIGQUIT,
                "TERM" => libc::SIGTERM,
                "USR1" => libc::SIGUSR1,
                "USR2" => libc::SIGUSR2,
                other => other.parse::<i32>().unwrap_or(-1),
            };
            if n < 0 {
                continue;
            }
            if action == "-" {
                self.traps.remove(&n);
            } else {
                self.traps.insert(n, action.clone());
            }
        }
        0
    }

    fn bi_getopts(&mut self, args: &[String]) -> i32 {
        let Some(optstring) = args.first() else {
            return 2;
        };
        let Some(name) = args.get(1) else {
            return 2;
        };
        let argv: Vec<String> = if args.len() > 2 {
            args[2..].to_vec()
        } else {
            self.positional.clone()
        };
        if self.optind >= argv.len() + 1 {
            return 1;
        }
        let idx = self.optind - 1;
        let Some(arg) = argv.get(idx) else {
            return 1;
        };
        if !arg.starts_with('-') || arg == "-" {
            return 1;
        }
        if self.optoffset == 0 {
            self.optoffset = 1;
        }
        let chars: Vec<char> = arg.chars().collect();
        if self.optoffset >= chars.len() {
            self.optind += 1;
            self.optoffset = 0;
            return 1;
        }
        let c = chars[self.optoffset];
        self.optoffset += 1;
        if self.optoffset >= chars.len() {
            self.optind += 1;
            self.optoffset = 0;
        }
        let os: Vec<char> = optstring.chars().collect();
        let Some(pos) = os.iter().position(|x| *x == c) else {
            self.set_var("OPTARG", c.to_string());
            return 2;
        };
        let takes_arg = os.get(pos + 1) == Some(&':');
        if takes_arg {
            if self.optoffset > 0 {
                let rest: String = chars[self.optoffset..].iter().collect();
                self.optind += 1;
                self.optoffset = 0;
                self.set_var("OPTARG", rest);
            } else if let Some(v) = argv.get(self.optind.saturating_sub(1)).cloned() {
                self.optind += 1;
                self.set_var("OPTARG", v);
            } else {
                return 2;
            }
        }
        self.set_var(name, c.to_string());
        0
    }
}

fn which(name: &str) -> Option<String> {
    if name.contains('/') {
        return Some(name.to_string()).filter(|p| std::path::Path::new(p).exists());
    }
    let path = std::env::var("PATH").unwrap_or_else(|_| "/bin:/usr/bin".into());
    for dir in path.split(':') {
        let candidate = format!("{dir}/{name}");
        if std::path::Path::new(&candidate).exists() {
            return Some(candidate);
        }
    }
    None
}

/// Read one line from stdin, terminated by LF or CR. None on EOF.
fn read_repl_line() -> Option<String> {
    use std::io::Read;
    let stdin = std::io::stdin();
    let mut h = stdin.lock();
    let mut bytes: Vec<u8> = Vec::new();
    let mut b = [0u8; 1];
    loop {
        match h.read(&mut b) {
            Ok(0) => {
                if bytes.is_empty() {
                    return None;
                }
                break;
            }
            Ok(_) => {
                if b[0] == b'\n' || b[0] == b'\r' {
                    break;
                }
                bytes.push(b[0]);
            }
            Err(_) => {
                if bytes.is_empty() {
                    return None;
                }
                break;
            }
        }
    }
    Some(String::from_utf8_lossy(&bytes).into_owned())
}

pub fn shell_main(args: &[String]) -> i32 {
    let mut interactive = std::io::stdin().is_terminal();
    let mut cmd_string: Option<String> = None;
    let mut script: Option<String> = None;
    let mut opts = Opts::default();
    let mut positional: Vec<String> = Vec::new();

    let mut i = 0;
    while i < args.len() {
        let a = args[i].clone();
        match a.as_str() {
            "-c" => {
                i += 1;
                cmd_string = args.get(i).cloned();
            }
            "-i" => interactive = true,
            "-e" => opts.errexit = true,
            "-u" => opts.nounset = true,
            "-x" => opts.xtrace = true,
            "-l" | "--login" | "-s" | "-n" => {}
            "--" => {
                i += 1;
                if let Some(s) = args.get(i) {
                    script = Some(s.clone());
                    i += 1;
                }
                break;
            }
            s if s.starts_with('-') && s.len() > 1 => {}
            _ => {
                script = Some(a.clone());
                i += 1;
                break;
            }
        }
        i += 1;
    }
    if i < args.len() {
        positional = args[i..].to_vec();
    }

    let mut sh = Shell::new(interactive);
    sh.opts = opts;

    if let Some(cmd) = cmd_string {
        if let Some(first) = positional.first() {
            sh.vars.insert("0".into(), first.clone());
        }
        sh.positional = positional.into_iter().skip(1).collect();
        if !interactive {
            sh.install_signals();
        }
        sh.run_source(&cmd);
        sh.run_exit_trap();
        return if sh.exit_requested {
            sh.exit_code
        } else {
            sh.status
        };
    }

    if let Some(path) = script {
        match std::fs::read_to_string(&path) {
            Ok(text) => {
                sh.positional = positional;
                sh.install_signals();
                sh.run_source(&text);
                sh.run_exit_trap();
                return if sh.exit_requested {
                    sh.exit_code
                } else {
                    sh.status
                };
            }
            Err(e) => {
                eprintln!("sh: {path}: {e}");
                return 127;
            }
        }
    }

    if interactive {
        sh.positional = positional;
        return sh.repl();
    }

    let mut text = String::new();
    let _ = std::io::stdin().read_to_string(&mut text);
    sh.positional = positional;
    sh.install_signals();
    sh.run_source(&text);
    sh.run_exit_trap();
    if sh.exit_requested {
        sh.exit_code
    } else {
        sh.status
    }
}
