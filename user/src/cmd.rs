//! Small POSIX-style utilities.  One static binary, dispatched by argv[0].

use std::fs;
use std::io::{self, Read, Write};
use std::path::Path;

pub fn dispatch(name: &str, args: &[String]) -> Option<i32> {
    let code = match name {
        "sh" => crate::sh::shell_main(args),
        "getty" => crate::getty::getty_main(args),
        "ls" => ls(args),
        "cat" => cat(args),
        "echo" => echo(args),
        "pwd" => pwd(args),
        "uname" => uname(args),
        "hostname" => hostname(args),
        "mkdir" => mkdir(args),
        "rmdir" => rmdir(args),
        "rm" => rm(args),
        "cp" => cp(args),
        "mv" => mv(args),
        "ln" => ln(args),
        "touch" => touch(args),
        "head" => head(args),
        "tail" => tail(args),
        "wc" => wc(args),
        "grep" => return crate::cmd2::dispatch("grep", args),
        "sleep" => sleep_cmd(args),
        "date" => date(args),
        "id" => id(args),
        "whoami" => whoami(args),
        "ps" => ps(args),
        "kill" => kill(args),
        "true" => 0,
        "false" => 1,
        "test" | "[" => test_applet(args, name == "["),
        "clear" => clear(args),
        "env" => env(args),
        "mount" => mount(args),
        "chmod" => chmod(args),
        "stat" => stat(args),
        "yes" => yes(args),
        _ => return crate::cmd2::dispatch(name, args),
    };
    Some(code)
}

/// Shared with the shell's `printf` builtin.
pub fn printf_applet(args: &[String]) -> i32 {
    crate::cmd2::printf(args)
}

fn out(s: &str) {
    let mut stdout = io::stdout();
    let _ = writeln!(stdout, "{s}");
}

fn read_all(path: &str) -> io::Result<Vec<u8>> {
    if path == "/dev/stdin" {
        let mut buf = Vec::new();
        io::stdin().read_to_end(&mut buf)?;
        return Ok(buf);
    }
    let mut f = fs::File::open(path)?;
    let mut buf = Vec::new();
    f.read_to_end(&mut buf)?;
    Ok(buf)
}

fn mode_string(mode: u32, is_dir: bool) -> String {
    let mut s = String::with_capacity(10);
    s.push(if is_dir { 'd' } else { '-' });
    for shift in [6, 3, 0] {
        let bits = (mode >> shift) & 0o7;
        s.push(if bits & 0o4 != 0 { 'r' } else { '-' });
        s.push(if bits & 0o2 != 0 { 'w' } else { '-' });
        s.push(if bits & 0o1 != 0 { 'x' } else { '-' });
    }
    s
}

fn print_entry(path: &Path, display: &str, long: bool) {
    if !long {
        out(display);
        return;
    }
    match fs::symlink_metadata(path) {
        Ok(md) => {
            use std::os::unix::fs::MetadataExt;
            out(&format!(
                "{} {:>3} {:>5} {:>5} {:>10} {}",
                mode_string(md.mode(), md.is_dir()),
                md.nlink(),
                md.uid(),
                md.gid(),
                md.len(),
                display
            ));
        }
        Err(e) => eprintln!("ls: {display}: {e}"),
    }
}

fn ls(args: &[String]) -> i32 {
    let mut long = false;
    let mut all = false;
    let mut dirs_as_files = false;
    let mut paths: Vec<String> = Vec::new();
    for a in args {
        if a.starts_with('-') && a.len() > 1 {
            for c in a.chars().skip(1) {
                match c {
                    'l' => long = true,
                    'a' => all = true,
                    'd' => dirs_as_files = true,
                    _ => {}
                }
            }
        } else {
            paths.push(a.clone());
        }
    }
    if paths.is_empty() {
        paths.push(".".to_string());
    }
    let multiple = paths.len() > 1;
    let mut code = 0;

    for p in &paths {
        let path = Path::new(p);
        match fs::metadata(path) {
            Ok(md) if md.is_dir() && !dirs_as_files => {
                if multiple {
                    out(&format!("{p}:"));
                }
                let mut names: Vec<String> = match fs::read_dir(path) {
                    Ok(rd) => rd
                        .flatten()
                        .map(|e| e.file_name().to_string_lossy().into_owned())
                        .collect(),
                    Err(e) => {
                        eprintln!("ls: {p}: {e}");
                        code = 1;
                        continue;
                    }
                };
                names.sort();
                for name in names {
                    if !all && name.starts_with('.') {
                        continue;
                    }
                    print_entry(&path.join(&name), &name, long);
                }
                if multiple {
                    println!();
                }
            }
            Ok(_) => print_entry(path, p, long),
            Err(e) => {
                eprintln!("ls: {p}: {e}");
                code = 1;
            }
        }
    }
    code
}

fn cat(args: &[String]) -> i32 {
    if args.is_empty() {
        let mut buf = [0u8; 8192];
        let mut stdin = io::stdin();
        loop {
            match stdin.read(&mut buf) {
                Ok(0) => return 0,
                Ok(n) => {
                    let _ = io::stdout().write_all(&buf[..n]);
                }
                Err(_) => return 1,
            }
        }
    }
    let mut code = 0;
    for p in args {
        match read_all(p) {
            Ok(data) => {
                let _ = io::stdout().write_all(&data);
            }
            Err(e) => {
                eprintln!("cat: {p}: {e}");
                code = 1;
            }
        }
    }
    code
}

fn echo(args: &[String]) -> i32 {
    let mut start = 0;
    let mut newline = true;
    if args.first().map(|s| s.as_str()) == Some("-n") {
        newline = false;
        start = 1;
    }
    let text = args[start..].join(" ");
    if newline {
        out(&text);
    } else {
        print!("{text}");
        let _ = io::stdout().flush();
    }
    0
}

fn pwd(_args: &[String]) -> i32 {
    match std::env::current_dir() {
        Ok(p) => {
            out(&p.to_string_lossy());
            0
        }
        Err(e) => {
            eprintln!("pwd: {e}");
            1
        }
    }
}

fn uname(args: &[String]) -> i32 {
    let mut u: libc::utsname = unsafe { std::mem::zeroed() };
    if unsafe { libc::uname(&mut u) } != 0 {
        return 1;
    }
    let field = |arr: &[libc::c_char]| -> String {
        let bytes: Vec<u8> = arr
            .iter()
            .take_while(|c| **c != 0)
            .map(|c| *c as u8)
            .collect();
        String::from_utf8_lossy(&bytes).into_owned()
    };
    let all = args.iter().any(|a| a == "-a");
    if all {
        out(&format!(
            "{} {} {} {} {}",
            field(&u.sysname),
            field(&u.nodename),
            field(&u.release),
            field(&u.version),
            field(&u.machine)
        ));
        return 0;
    }
    for a in args {
        match a.as_str() {
            "-s" => out(&field(&u.sysname)),
            "-n" => out(&field(&u.nodename)),
            "-r" => out(&field(&u.release)),
            "-v" => out(&field(&u.version)),
            "-m" => out(&field(&u.machine)),
            "-o" => out("LipOS"),
            _ => out(&field(&u.sysname)),
        }
    }
    if args.is_empty() {
        out(&field(&u.sysname));
    }
    0
}

fn hostname(args: &[String]) -> i32 {
    match args.first() {
        None => {
            let mut buf = [0u8; 256];
            if unsafe { libc::gethostname(buf.as_mut_ptr() as *mut libc::c_char, buf.len()) } != 0 {
                return 1;
            }
            let end = buf.iter().position(|c| *c == 0).unwrap_or(buf.len());
            out(&String::from_utf8_lossy(&buf[..end]));
            0
        }
        Some(name) => {
            let rc = unsafe { libc::sethostname(name.as_ptr() as *const libc::c_char, name.len()) };
            if rc != 0 {
                eprintln!("hostname: {}", io::Error::last_os_error());
                return 1;
            }
            0
        }
    }
}

fn mkdir(args: &[String]) -> i32 {
    let mut parents = false;
    let mut code = 0;
    for a in args {
        if a == "-p" {
            parents = true;
            continue;
        }
        let r = if parents {
            fs::create_dir_all(a)
        } else {
            fs::create_dir(a)
        };
        if let Err(e) = r {
            eprintln!("mkdir: {a}: {e}");
            code = 1;
        }
    }
    code
}

fn rmdir(args: &[String]) -> i32 {
    let mut code = 0;
    for a in args {
        if let Err(e) = fs::remove_dir(a) {
            eprintln!("rmdir: {a}: {e}");
            code = 1;
        }
    }
    code
}

fn rm(args: &[String]) -> i32 {
    let mut recursive = false;
    let mut force = false;
    let mut code = 0;
    for a in args {
        if a.starts_with('-') && a.len() > 1 {
            for c in a.chars().skip(1) {
                match c {
                    'r' | 'R' => recursive = true,
                    'f' => force = true,
                    _ => {}
                }
            }
            continue;
        }
        let path = Path::new(a);
        let result = match fs::symlink_metadata(path) {
            Ok(md) if md.is_dir() && recursive => fs::remove_dir_all(path),
            Ok(md) if md.is_dir() => {
                if force {
                    Ok(())
                } else {
                    eprintln!("rm: {a}: is a directory");
                    code = 1;
                    continue;
                }
            }
            Ok(_) => fs::remove_file(path),
            Err(_) if force => Ok(()),
            Err(e) => Err(e),
        };
        if let Err(e) = result {
            eprintln!("rm: {a}: {e}");
            code = 1;
        }
    }
    code
}

fn copy_file(from: &Path, to: &Path) -> io::Result<()> {
    let data = fs::read(from)?;
    fs::write(to, &data)?;
    // POSIX: the destination keeps the permission bits of the source.
    if let Ok(md) = fs::metadata(from) {
        use std::os::unix::fs::PermissionsExt;
        let mode = md.permissions().mode();
        let _ = fs::set_permissions(to, fs::Permissions::from_mode(mode));
    }
    Ok(())
}

fn cp(args: &[String]) -> i32 {
    let mut recursive = false;
    let mut files: Vec<String> = Vec::new();
    for a in args {
        if a.starts_with('-') && a.len() > 1 {
            if a.contains('r') || a.contains('R') {
                recursive = true;
            }
        } else {
            files.push(a.clone());
        }
    }
    if files.len() < 2 {
        eprintln!("usage: cp [-r] src... dst");
        return 2;
    }
    let dst = files.pop().unwrap();
    let dst_path = Path::new(&dst);
    let mut code = 0;
    for src in &files {
        let src_path = Path::new(src);
        let target = if dst_path.is_dir() {
            match src_path.file_name() {
                Some(name) => dst_path.join(name),
                None => {
                    code = 1;
                    continue;
                }
            }
        } else {
            dst_path.to_path_buf()
        };
        let meta = match fs::symlink_metadata(src_path) {
            Ok(m) => m,
            Err(e) => {
                eprintln!("cp: {src}: {e}");
                code = 1;
                continue;
            }
        };
        let result = if meta.is_dir() {
            if !recursive {
                eprintln!("cp: {src}: is a directory (use -r)");
                code = 1;
                continue;
            }
            copy_dir(src_path, &target)
        } else {
            copy_file(src_path, &target)
        };
        if let Err(e) = result {
            eprintln!("cp: {src}: {e}");
            code = 1;
        }
    }
    code
}

fn copy_dir(from: &Path, to: &Path) -> io::Result<()> {
    fs::create_dir_all(to)?;
    for entry in fs::read_dir(from)? {
        let entry = entry?;
        let src = entry.path();
        let dst = to.join(entry.file_name());
        if entry.file_type()?.is_dir() {
            copy_dir(&src, &dst)?;
        } else {
            copy_file(&src, &dst)?;
        }
    }
    Ok(())
}

fn mv(args: &[String]) -> i32 {
    if args.len() != 2 {
        eprintln!("usage: mv src dst");
        return 2;
    }
    match fs::rename(&args[0], &args[1]) {
        Ok(()) => 0,
        Err(_) => {
            // cross-device: copy then delete
            let code = cp(&[args[0].clone(), args[1].clone()]);
            if code == 0 {
                let _ = fs::remove_file(&args[0]);
            }
            code
        }
    }
}

fn ln(args: &[String]) -> i32 {
    let mut symbolic = false;
    let mut files: Vec<String> = Vec::new();
    for a in args {
        if a == "-s" {
            symbolic = true;
        } else {
            files.push(a.clone());
        }
    }
    if files.len() != 2 {
        eprintln!("usage: ln [-s] target link");
        return 2;
    }
    let result = if symbolic {
        std::os::unix::fs::symlink(&files[0], &files[1])
    } else {
        fs::hard_link(&files[0], &files[1])
    };
    match result {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("ln: {e}");
            1
        }
    }
}

fn touch(args: &[String]) -> i32 {
    let mut code = 0;
    for a in args {
        if let Err(e) = fs::OpenOptions::new().create(true).append(true).open(a) {
            eprintln!("touch: {a}: {e}");
            code = 1;
        }
    }
    code
}

fn head(args: &[String]) -> i32 {
    let mut count = 10usize;
    let mut files: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-n" => {
                i += 1;
                count = args.get(i).and_then(|s| s.parse().ok()).unwrap_or(10);
            }
            // POSIX also allows the obsolete `-number` form.
            other => match other.strip_prefix('-').and_then(|s| s.parse::<usize>().ok()) {
                Some(n) if !other.is_empty() => count = n,
                _ => files.push(other.to_string()),
            },
        }
        i += 1;
    }
    if files.is_empty() {
        files.push("/dev/stdin".to_string());
    }
    let mut code = 0;
    for f in &files {
        match read_all(f) {
            Ok(data) => {
                let text = String::from_utf8_lossy(&data);
                for line in text.lines().take(count) {
                    out(line);
                }
            }
            Err(e) => {
                eprintln!("head: {f}: {e}");
                code = 1;
            }
        }
    }
    code
}

fn tail(args: &[String]) -> i32 {
    let mut count = 10usize;
    let mut files: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-n" => {
                i += 1;
                count = args.get(i).and_then(|s| s.parse().ok()).unwrap_or(10);
            }
            // POSIX also allows the obsolete `-number` form.
            other => match other.strip_prefix('-').and_then(|s| s.parse::<usize>().ok()) {
                Some(n) if !other.is_empty() => count = n,
                _ => files.push(other.to_string()),
            },
        }
        i += 1;
    }
    if files.is_empty() {
        files.push("/dev/stdin".to_string());
    }
    let mut code = 0;
    for f in &files {
        match read_all(f) {
            Ok(data) => {
                let text = String::from_utf8_lossy(&data);
                let lines: Vec<&str> = text.lines().collect();
                let start = lines.len().saturating_sub(count);
                for line in &lines[start..] {
                    out(line);
                }
            }
            Err(e) => {
                eprintln!("tail: {f}: {e}");
                code = 1;
            }
        }
    }
    code
}

fn wc(args: &[String]) -> i32 {
    let mut lines_only = false;
    let mut words_only = false;
    let mut bytes_only = false;
    let mut files: Vec<String> = Vec::new();
    for a in args {
        match a.as_str() {
            "-l" => lines_only = true,
            "-w" => words_only = true,
            "-c" => bytes_only = true,
            other => files.push(other.to_string()),
        }
    }
    if files.is_empty() {
        files.push("/dev/stdin".to_string());
    }
    for f in &files {
        match read_all(f) {
            Ok(data) => {
                let text = String::from_utf8_lossy(&data);
                let lines = text.lines().count();
                let words = text.split_whitespace().count();
                let label = if f == "/dev/stdin" {
                    String::new()
                } else {
                    format!(" {f}")
                };
                if lines_only {
                    out(&format!("{lines}{label}"));
                } else if words_only {
                    out(&format!("{words}{label}"));
                } else if bytes_only {
                    out(&format!("{}{label}", data.len()));
                } else {
                    out(&format!("{lines} {words} {}{label}", data.len()));
                }
            }
            Err(e) => {
                eprintln!("wc: {f}: {e}");
                return 1;
            }
        }
    }
    0
}

fn grep(args: &[String]) -> i32 {
    let mut ignore_case = false;
    let mut invert = false;
    let mut numbered = false;
    let mut pattern: Option<String> = None;
    let mut files: Vec<String> = Vec::new();
    for a in args {
        if a.starts_with('-') && a.len() > 1 && pattern.is_none() {
            for c in a.chars().skip(1) {
                match c {
                    'i' => ignore_case = true,
                    'v' => invert = true,
                    'n' => numbered = true,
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
        eprintln!("usage: grep [-i] [-v] [-n] pattern [file...]");
        return 2;
    };
    if files.is_empty() {
        files.push("/dev/stdin".to_string());
    }
    let needle = if ignore_case {
        pattern.to_lowercase()
    } else {
        pattern.clone()
    };
    let mut matched_any = false;
    for f in &files {
        let data = match read_all(f) {
            Ok(d) => d,
            Err(e) => {
                eprintln!("grep: {f}: {e}");
                return 2;
            }
        };
        let text = String::from_utf8_lossy(&data);
        for (i, line) in text.lines().enumerate() {
            let hay = if ignore_case {
                line.to_lowercase()
            } else {
                line.to_string()
            };
            let hit = hay.contains(&needle) != invert;
            if hit {
                matched_any = true;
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
    if matched_any {
        0
    } else {
        1
    }
}

fn sleep_cmd(args: &[String]) -> i32 {
    let secs: f64 = args
        .first()
        .and_then(|s| s.parse().ok())
        .unwrap_or(0.0);
    if secs < 0.0 {
        return 1;
    }
    std::thread::sleep(std::time::Duration::from_secs_f64(secs));
    0
}

fn date(args: &[String]) -> i32 {
    let now = unsafe { libc::time(std::ptr::null_mut()) };
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    unsafe { libc::gmtime_r(&now, &mut tm) };
    let fmt = args
        .first()
        .map(|a| a.trim_start_matches('+').to_string())
        .unwrap_or_else(|| "%a %b %e %H:%M:%S UTC %Y".to_string());
    let Ok(cfmt) = std::ffi::CString::new(fmt) else {
        return 1;
    };
    let mut buf = [0u8; 256];
    let n = unsafe {
        libc::strftime(
            buf.as_mut_ptr() as *mut libc::c_char,
            buf.len(),
            cfmt.as_ptr(),
            &tm,
        )
    };
    out(&String::from_utf8_lossy(&buf[..n]));
    0
}

fn id(_args: &[String]) -> i32 {
    let uid = unsafe { libc::getuid() };
    let gid = unsafe { libc::getgid() };
    out(&format!("uid={uid} gid={gid}"));
    0
}

fn whoami(_args: &[String]) -> i32 {
    let uid = unsafe { libc::getuid() };
    let passwd = fs::read_to_string("/etc/passwd").unwrap_or_default();
    for line in passwd.lines() {
        let mut parts = line.split(':');
        let name = parts.next().unwrap_or("");
        let _pw = parts.next();
        let id: u32 = parts.next().and_then(|s| s.parse().ok()).unwrap_or(u32::MAX);
        if id == uid {
            out(name);
            return 0;
        }
    }
    out(&uid.to_string());
    0
}

fn ps(_args: &[String]) -> i32 {
    out("  PID COMMAND");
    let mut pids: Vec<u32> = Vec::new();
    if let Ok(rd) = fs::read_dir("/proc") {
        for entry in rd.flatten() {
            if let Ok(pid) = entry.file_name().to_string_lossy().parse::<u32>() {
                pids.push(pid);
            }
        }
    }
    pids.sort();
    for pid in pids {
        if let Ok(comm) = fs::read_to_string(format!("/proc/{pid}/comm")) {
            out(&format!("{pid:>5} {}", comm.trim()));
        }
    }
    0
}

fn signal_number(name: &str) -> Option<libc::c_int> {
    let n = match name.trim_start_matches('-').to_ascii_uppercase().as_str() {
        "HUP" => libc::SIGHUP,
        "INT" => libc::SIGINT,
        "QUIT" => libc::SIGQUIT,
        "KILL" => libc::SIGKILL,
        "TERM" => libc::SIGTERM,
        "USR1" => libc::SIGUSR1,
        "USR2" => libc::SIGUSR2,
        "STOP" => libc::SIGSTOP,
        "CONT" => libc::SIGCONT,
        other => other.parse::<libc::c_int>().ok()?,
    };
    Some(n)
}

fn kill(args: &[String]) -> i32 {
    let mut sig = libc::SIGTERM;
    let mut pids: Vec<libc::pid_t> = Vec::new();
    for a in args {
        if a.starts_with('-') && a.len() > 1 {
            match signal_number(a) {
                Some(s) => sig = s,
                None => {
                    eprintln!("kill: unknown signal {a}");
                    return 2;
                }
            }
        } else if let Ok(pid) = a.parse::<libc::pid_t>() {
            pids.push(pid);
        }
    }
    if pids.is_empty() {
        eprintln!("usage: kill [-SIGNAL] pid...");
        return 2;
    }
    let mut code = 0;
    for pid in pids {
        if unsafe { libc::kill(pid, sig) } != 0 {
            eprintln!("kill: {pid}: {}", io::Error::last_os_error());
            code = 1;
        }
    }
    code
}

pub fn test_applet(args: &[String], bracket: bool) -> i32 {
    let mut a: Vec<&str> = args.iter().map(|s| s.as_str()).collect();
    if bracket {
        if a.last() == Some(&"]") {
            a.pop();
        } else {
            eprintln!("test: missing ]");
            return 2;
        }
    }
    if eval(&a) {
        0
    } else {
        1
    }
}

fn access(path: &str, mode: libc::c_int) -> bool {
    match std::ffi::CString::new(path) {
        Ok(c) => (unsafe { libc::access(c.as_ptr(), mode) }) == 0,
        Err(_) => false,
    }
}

fn num(s: &str) -> i64 {
    s.parse().unwrap_or(0)
}

fn unary(op: &str, arg: &str) -> bool {
    let p = Path::new(arg);
    match op {
        "-e" => p.exists(),
        "-f" => p.is_file(),
        "-d" => p.is_dir(),
        "-s" => fs::metadata(p).map(|m| m.len() > 0).unwrap_or(false),
        "-z" => arg.is_empty(),
        "-n" => !arg.is_empty(),
        "-r" => access(arg, libc::R_OK),
        "-w" => access(arg, libc::W_OK),
        "-x" => access(arg, libc::X_OK),
        _ => false,
    }
}

fn eval(a: &[&str]) -> bool {
    match a.len() {
        0 => false,
        1 => !a[0].is_empty(),
        2 if a[0] == "!" => !eval(&a[1..]),
        2 => unary(a[0], a[1]),
        3 => match a[1] {
            "=" => a[0] == a[2],
            "!=" => a[0] != a[2],
            "-eq" => num(a[0]) == num(a[2]),
            "-ne" => num(a[0]) != num(a[2]),
            "-lt" => num(a[0]) < num(a[2]),
            "-le" => num(a[0]) <= num(a[2]),
            "-gt" => num(a[0]) > num(a[2]),
            "-ge" => num(a[0]) >= num(a[2]),
            _ => false,
        },
        _ => false,
    }
}

fn clear(_args: &[String]) -> i32 {
    print!("\x1b[2J\x1b[H");
    let _ = io::stdout().flush();
    0
}

fn env(_args: &[String]) -> i32 {
    let mut vars: Vec<(String, String)> = std::env::vars().collect();
    vars.sort();
    for (k, v) in vars {
        out(&format!("{k}={v}"));
    }
    0
}

fn mount(args: &[String]) -> i32 {
    if args.is_empty() {
        return cat(&["/proc/mounts".to_string()]);
    }
    let mut fstype: Option<String> = None;
    let mut pos: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-t" => {
                i += 1;
                fstype = args.get(i).cloned();
            }
            other => pos.push(other.to_string()),
        }
        i += 1;
    }
    if pos.len() < 2 {
        eprintln!("usage: mount [-t type] device directory");
        return 2;
    }
    let candidates: Vec<String> = match fstype {
        Some(t) => vec![t],
        None => ["btrfs", "ext4", "vfat", "tmpfs", "proc", "sysfs", "devtmpfs"]
            .iter()
            .map(|s| s.to_string())
            .collect(),
    };
    let Ok(src) = std::ffi::CString::new(pos[0].clone()) else {
        return 2;
    };
    let Ok(tgt) = std::ffi::CString::new(pos[1].clone()) else {
        return 2;
    };
    for t in candidates {
        let Ok(fs) = std::ffi::CString::new(t.clone()) else {
            continue;
        };
        let rc = unsafe {
            libc::mount(
                src.as_ptr(),
                tgt.as_ptr(),
                fs.as_ptr(),
                0,
                std::ptr::null(),
            )
        };
        if rc == 0 {
            return 0;
        }
    }
    eprintln!("mount: {}: {}", pos[1], io::Error::last_os_error());
    1
}

fn chmod(args: &[String]) -> i32 {
    if args.len() < 2 {
        eprintln!("usage: chmod MODE file...");
        return 2;
    }
    let mode = match u32::from_str_radix(&args[0], 8) {
        Ok(m) => m,
        Err(_) => {
            eprintln!("chmod: only octal modes are supported");
            return 2;
        }
    };
    let mut code = 0;
    for path in &args[1..] {
        let Ok(c) = std::ffi::CString::new(path.clone()) else {
            code = 1;
            continue;
        };
        if unsafe { libc::chmod(c.as_ptr(), mode) } != 0 {
            eprintln!("chmod: {path}: {}", io::Error::last_os_error());
            code = 1;
        }
    }
    code
}

fn stat(args: &[String]) -> i32 {
    let mut code = 0;
    for path in args {
        match fs::symlink_metadata(path) {
            Ok(md) => {
                use std::os::unix::fs::MetadataExt;
                out(&format!("  File: {path}"));
                out(&format!(
                    "  Size: {:<10} Type: {}",
                    md.len(),
                    if md.is_dir() { "directory" } else { "regular file" }
                ));
                out(&format!(
                    "  Mode: {} ({:o})  Uid: {}  Gid: {}",
                    mode_string(md.mode(), md.is_dir()),
                    md.mode() & 0o7777,
                    md.uid(),
                    md.gid()
                ));
            }
            Err(e) => {
                eprintln!("stat: {path}: {e}");
                code = 1;
            }
        }
    }
    code
}

fn yes(_args: &[String]) -> i32 {
    loop {
        out("y");
    }
}
