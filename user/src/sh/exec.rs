//! Executor: pipelines, redirections, control flow, functions.

use super::ast::*;
use super::expand;
use super::lexer::LITERAL;
use super::Shell;
use std::ffi::CString;

impl Shell {
    pub fn run_program(&mut self, list: &[AndOr]) -> i32 {
        let st = self.run_list(list, false);
        self.status = st;
        st
    }

    pub fn run_list(&mut self, list: &[AndOr], cond: bool) -> i32 {
        let mut st = self.status;
        for ao in list {
            if self.exit_requested {
                return st;
            }
            self.check_traps();
            st = self.run_andor(ao, cond);
            self.status = st;
            if self.break_level > 0 || self.continue_level > 0 || self.return_requested {
                return st;
            }
        }
        st
    }

    fn run_andor(&mut self, ao: &AndOr, cond: bool) -> i32 {
        let mut st = 0;
        let n = ao.items.len();
        for (i, (sep, pipeline)) in ao.items.iter().enumerate() {
            if i > 0 {
                match sep {
                    Sep::And => {
                        if st != 0 {
                            continue;
                        }
                    }
                    Sep::Or => {
                        if st == 0 {
                            continue;
                        }
                    }
                    Sep::Always => {}
                }
            }
            st = self.run_pipeline(pipeline, cond || n > 1);
        }
        st
    }

    fn run_pipeline(&mut self, p: &Pipeline, cond: bool) -> i32 {
        let mut st = if p.cmds.len() == 1 {
            self.run_cmd(&p.cmds[0], cond)
        } else {
            self.run_forked_pipeline(&p.cmds)
        };
        if p.negated {
            st = if st == 0 { 1 } else { 0 };
        }
        self.status = st;
        if self.opts.errexit && !cond && !p.negated && st != 0 && !self.exit_requested {
            self.exit_requested = true;
            self.exit_code = st;
        }
        st
    }

    fn run_cmd(&mut self, cmd: &Cmd, cond: bool) -> i32 {
        match cmd {
            Cmd::Simple(s) => self.run_simple(s, cond),
            Cmd::Redirs(inner, redirs) => {
                let saved = self.apply_redirs(redirs);
                let st = self.run_cmd(inner, cond);
                self.restore_redirs(saved);
                st
            }
            Cmd::Subshell(list) => self.run_subshell(list),
            Cmd::Group(list) => self.run_list(list, cond),
            Cmd::If(branches, else_body) => {
                for (c, body) in branches {
                    let st = self.run_list(c, true);
                    if st == 0 {
                        return self.run_list(body, cond);
                    }
                }
                match else_body {
                    Some(b) => self.run_list(b, cond),
                    None => 0,
                }
            }
            Cmd::For { var, words, body } => {
                let items: Vec<String> = match words {
                    Some(ws) => {
                        let mut v = Vec::new();
                        for w in ws {
                            v.extend(expand::expand_fields(self, w));
                        }
                        v
                    }
                    None => self.positional.clone(),
                };
                let mut st = 0;
                for item in items {
                    self.set_var(var, item);
                    if self.opts.xtrace {
                        eprintln!("+ {var}={}", self.var_str(var));
                    }
                    st = self.run_list(body, cond);
                    if self.break_level > 0 {
                        self.break_level -= 1;
                        break;
                    }
                    if self.continue_level > 0 {
                        self.continue_level -= 1;
                        continue;
                    }
                    if self.return_requested || self.exit_requested {
                        break;
                    }
                }
                st
            }
            Cmd::While { until, cond: c, body } => {
                let mut st = 0;
                loop {
                    let cv = self.run_list(c, true);
                    let keep = if *until { cv != 0 } else { cv == 0 };
                    if !keep {
                        break;
                    }
                    st = self.run_list(body, cond);
                    if self.break_level > 0 {
                        self.break_level -= 1;
                        break;
                    }
                    if self.continue_level > 0 {
                        self.continue_level -= 1;
                    }
                    if self.return_requested || self.exit_requested {
                        break;
                    }
                }
                st
            }
            Cmd::Case { word, arms } => {
                let value = expand::expand_single(self, word);
                for (pats, body) in arms {
                    for p in pats {
                        let pat = expand::expand_pattern(self, p);
                        if expand::wildcard(&pat, &value) {
                            return self.run_list(body, cond);
                        }
                    }
                }
                0
            }
            Cmd::FuncDef { name, body } => {
                self.funcs.insert(name.clone(), body.clone());
                0
            }
        }
    }

    fn run_subshell(&mut self, list: &[AndOr]) -> i32 {
        match unsafe { libc::fork() } {
            -1 => {
                eprintln!("sh: fork: {}", std::io::Error::last_os_error());
                1
            }
            0 => {
                self.reset_signals();
                let st = self.run_list(list, false);
                self.flush();
                unsafe { libc::_exit(st & 0xff) }
            }
            pid => self.wait_pid(pid),
        }
    }

    fn run_simple(&mut self, s: &Simple, _cond: bool) -> i32 {
        // assignments first, left to right
        let mut assigns: Vec<(String, String)> = Vec::new();
        for (name, raw) in &s.assigns {
            let v = expand::expand_single(self, raw);
            assigns.push((name.clone(), v));
        }
        let mut argv: Vec<String> = Vec::new();
        for w in &s.argv {
            argv.extend(expand::expand_fields(self, w));
        }

        if argv.is_empty() {
            for (n, v) in assigns {
                self.set_var(&n, v);
            }
            let saved = self.apply_redirs(&s.redirs);
            self.restore_redirs(saved);
            return 0;
        }

        if self.opts.xtrace {
            eprintln!("+ {}", argv.join(" "));
        }

        let name = argv[0].clone();

        if self.is_builtin(&name) {
            let saved = self.apply_redirs(&s.redirs);
            let code = self.builtin(&name, &argv[1..]).unwrap_or(0);
            self.restore_redirs(saved);
            return code;
        }
        if let Some(body) = self.funcs.get(&name).cloned() {
            let saved = self.apply_redirs(&s.redirs);
            let saved_pos = std::mem::replace(&mut self.positional, argv[1..].to_vec());
            let saved_status = self.status;
            self.return_requested = false;
            let code = self.run_cmd(&body, false);
            self.return_requested = false;
            self.positional = saved_pos;
            self.status = saved_status;
            self.restore_redirs(saved);
            return code;
        }

        self.spawn(&argv, &s.redirs)
    }

    fn spawn(&mut self, argv: &[String], redirs: &[Redir]) -> i32 {
        match unsafe { libc::fork() } {
            -1 => {
                eprintln!("sh: fork: {}", std::io::Error::last_os_error());
                1
            }
            0 => {
                self.reset_signals();
                self.apply_redirs_child(redirs);
                self.exec_argv(argv);
                unsafe { libc::_exit(127) }
            }
            pid => self.wait_pid(pid),
        }
    }

    fn exec_argv(&self, argv: &[String]) -> ! {
        let cstrings: Vec<CString> = argv
            .iter()
            .map(|a| CString::new(a.as_str()).unwrap_or_default())
            .collect();
        let mut ptrs: Vec<*const libc::c_char> = cstrings.iter().map(|c| c.as_ptr()).collect();
        ptrs.push(std::ptr::null());
        unsafe {
            libc::execvp(cstrings[0].as_ptr(), ptrs.as_ptr());
        }
        let err = std::io::Error::last_os_error();
        eprintln!("sh: {}: {err}", argv[0]);
        unsafe { libc::_exit(127) }
    }

    fn run_forked_pipeline(&mut self, cmds: &[Cmd]) -> i32 {
        let n = cmds.len();
        let mut pids: Vec<libc::pid_t> = Vec::new();
        let mut in_fd: i32 = -1;

        for (i, cmd) in cmds.iter().enumerate() {
            let mut pipe_fds = [-1, -1];
            if i + 1 < n && unsafe { libc::pipe(pipe_fds.as_mut_ptr()) } != 0 {
                eprintln!("sh: pipe: {}", std::io::Error::last_os_error());
                return 1;
            }
            let pid = unsafe { libc::fork() };
            match pid {
                -1 => {
                    eprintln!("sh: fork: {}", std::io::Error::last_os_error());
                    return 1;
                }
                0 => {
                    self.reset_signals();
                    if in_fd != -1 {
                        unsafe {
                            libc::dup2(in_fd, 0);
                            libc::close(in_fd);
                        }
                    }
                    if pipe_fds[0] != -1 {
                        unsafe { libc::close(pipe_fds[0]) };
                        unsafe {
                            libc::dup2(pipe_fds[1], 1);
                            libc::close(pipe_fds[1]);
                        }
                    }
                    let st = self.run_cmd(cmd, false);
                    self.flush();
                    unsafe { libc::_exit(st & 0xff) }
                }
                _ => {
                    pids.push(pid);
                    if in_fd != -1 {
                        unsafe { libc::close(in_fd) };
                    }
                    if pipe_fds[0] != -1 {
                        unsafe { libc::close(pipe_fds[1]) };
                        in_fd = pipe_fds[0];
                    }
                }
            }
        }

        let mut status = 0;
        for pid in pids {
            let st = self.wait_pid(pid);
            status = st;
        }
        status
    }

    pub fn wait_pid(&mut self, pid: libc::pid_t) -> i32 {
        loop {
            let mut raw: libc::c_int = 0;
            let rc = unsafe { libc::waitpid(pid, &mut raw, 0) };
            if rc == pid {
                self.check_traps();
                return exit_status(raw);
            }
            if rc < 0 {
                let err = std::io::Error::last_os_error();
                if err.raw_os_error() == Some(libc::EINTR) {
                    self.check_traps();
                    continue;
                }
                return 127;
            }
        }
    }

    pub fn reset_signals(&self) {
        unsafe {
            for sig in [libc::SIGINT, libc::SIGQUIT, libc::SIGTERM, libc::SIGHUP] {
                libc::signal(sig, libc::SIG_DFL);
            }
        }
    }

    pub fn flush(&self) {
        let _ = std::io::Write::flush(&mut std::io::stdout());
    }

    // ------------------------------------------------------- redirections

    pub fn apply_redirs(&mut self, redirs: &[Redir]) -> Vec<(i32, i32)> {
        let mut saved = Vec::new();
        for r in redirs {
            let old = unsafe { libc::dup(r.fd) };
            saved.push((r.fd, old));
            self.apply_one_redir(r);
        }
        saved
    }

    pub fn restore_redirs(&mut self, saved: Vec<(i32, i32)>) {
        for (fd, old) in saved.into_iter().rev() {
            unsafe {
                if old >= 0 {
                    libc::dup2(old, fd);
                    libc::close(old);
                } else {
                    libc::close(fd);
                }
            }
        }
    }

    fn apply_redirs_child(&mut self, redirs: &[Redir]) {
        for r in redirs {
            self.apply_one_redir(r);
        }
    }

    fn apply_one_redir(&mut self, r: &Redir) {
        match &r.kind {
            RedirKind::Read(w) => {
                let path = expand::expand_single(self, w);
                let Ok(c) = CString::new(path.clone()) else {
                    return;
                };
                let fd = unsafe { libc::open(c.as_ptr(), libc::O_RDONLY) };
                if fd < 0 {
                    eprintln!("sh: {path}: {}", std::io::Error::last_os_error());
                    return;
                }
                unsafe {
                    libc::dup2(fd, r.fd);
                    libc::close(fd);
                }
            }
            RedirKind::Write(w, append) => {
                let path = expand::expand_single(self, w);
                let Ok(c) = CString::new(path.clone()) else {
                    return;
                };
                let mut flags = libc::O_WRONLY | libc::O_CREAT;
                flags |= if *append {
                    libc::O_APPEND
                } else {
                    libc::O_TRUNC
                };
                let fd = unsafe { libc::open(c.as_ptr(), flags, 0o644) };
                if fd < 0 {
                    eprintln!("sh: {path}: {}", std::io::Error::last_os_error());
                    return;
                }
                unsafe {
                    libc::dup2(fd, r.fd);
                    libc::close(fd);
                }
            }
            RedirKind::Dup(from) => {
                if *from >= 0 {
                    unsafe {
                        libc::dup2(*from, r.fd);
                    }
                }
            }
            RedirKind::HereDoc(idx) => {
                let (body, expand) = self.heres.get(*idx).cloned().unwrap_or_default();
                let body = if expand {
                    expand::expand_heredoc(self, &body)
                } else {
                    body
                };
                if let Some(fd) = memfd(&body) {
                    unsafe {
                        libc::dup2(fd, r.fd);
                        libc::close(fd);
                    }
                }
            }
        }
        let _ = LITERAL;
    }

    // -------------------------------------------------------------- traps

    pub fn check_traps(&mut self) {
        let sig = super::take_signal();
        if sig == 0 {
            return;
        }
        if let Some(cmd) = self.traps.get(&sig).cloned() {
            let saved = self.status;
            self.run_source(&cmd);
            self.status = saved;
        } else if sig == libc::SIGINT && self.interactive {
            self.flush();
        }
    }

    pub fn run_exit_trap(&mut self) {
        if let Some(cmd) = self.traps.get(&0).cloned() {
            // The trap still has to run even though the shell is already on its
            // way out: lift the exit request for its duration.
            let exiting = self.exit_requested;
            let code = self.exit_code;
            let status = self.status;
            self.exit_requested = false;
            self.run_source(&cmd);
            // the trap must not change the status being returned
            self.status = status;
            self.exit_requested = exiting;
            self.exit_code = code;
        }
    }
}

/// Anonymous, seekable buffer for a here-document body: no files touched.
fn memfd(body: &str) -> Option<libc::c_int> {
    let name = CString::new("sh-heredoc").ok()?;
    let fd = unsafe { libc::memfd_create(name.as_ptr(), 0) };
    if fd < 0 {
        return None;
    }
    let bytes = body.as_bytes();
    let mut off = 0;
    while off < bytes.len() {
        let n = unsafe {
            libc::write(
                fd,
                bytes[off..].as_ptr() as *const libc::c_void,
                bytes.len() - off,
            )
        };
        if n <= 0 {
            unsafe { libc::close(fd) };
            return None;
        }
        off += n as usize;
    }
    unsafe { libc::lseek(fd, 0, libc::SEEK_SET) };
    Some(fd)
}

pub fn exit_status(raw: libc::c_int) -> i32 {
    if libc::WIFEXITED(raw) {
        libc::WEXITSTATUS(raw)
    } else if libc::WIFSIGNALED(raw) {
        128 + libc::WTERMSIG(raw)
    } else {
        1
    }
}
