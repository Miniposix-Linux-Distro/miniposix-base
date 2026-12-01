//! Minimal getty: claims a tty, sets sane termios and hands over to the shell.

use std::os::unix::process::CommandExt;

fn cstr(s: &str) -> std::ffi::CString {
    std::ffi::CString::new(s).unwrap_or_default()
}

fn open_tty(name: &str) -> Option<libc::c_int> {
    let path = cstr(&format!("/dev/{name}"));
    let fd = unsafe { libc::open(path.as_ptr(), libc::O_RDWR) };
    if fd < 0 {
        return None;
    }
    unsafe {
        if libc::setsid() < 0 {
            // already a session leader: keep going, TIOCSCTTY below still applies
        }
        libc::ioctl(fd, libc::TIOCSCTTY as _, 0);
        for target in 0..3 {
            libc::dup2(fd, target);
        }
        if fd > 2 {
            libc::close(fd);
        }
    }
    Some(0)
}

fn sane_termios() {
    let mut t: libc::termios = unsafe { std::mem::zeroed() };
    if unsafe { libc::tcgetattr(0, &mut t) } != 0 {
        return;
    }
    t.c_iflag = libc::ICRNL | libc::IXON | libc::BRKINT | libc::ISTRIP;
    t.c_oflag = libc::OPOST | libc::ONLCR;
    t.c_cflag |= libc::CS8 | libc::CREAD | libc::HUPCL | libc::CLOCAL;
    t.c_lflag = libc::ISIG | libc::ICANON | libc::ECHO | libc::ECHOE | libc::ECHOK | libc::IEXTEN;
    t.c_cc[libc::VINTR as usize] = 0x03;
    t.c_cc[libc::VQUIT as usize] = 0x1c;
    t.c_cc[libc::VERASE as usize] = 0x7f;
    t.c_cc[libc::VKILL as usize] = 0x15;
    t.c_cc[libc::VEOF as usize] = 0x04;
    t.c_cc[libc::VMIN as usize] = 1;
    t.c_cc[libc::VTIME as usize] = 0;
    unsafe {
        libc::cfsetispeed(&mut t, libc::B38400);
        libc::cfsetospeed(&mut t, libc::B38400);
        libc::tcsetattr(0, libc::TCSANOW, &t);
    }
}

fn login_shell(user: &str) -> ! {
    let home = if user == "root" { "/root" } else { "/home" };
    let _ = std::env::set_current_dir(home);
    let mut cmd = std::process::Command::new("/bin/sh");
    cmd.arg("-l")
        .env("USER", user)
        .env("LOGNAME", user)
        .env("HOME", home)
        .env("SHELL", "/bin/sh")
        .env("PATH", "/bin:/usr/bin:/sbin:/usr/sbin")
        .env("TERM", "linux")
        .env("PWD", home);
    if user == "root" {
        cmd.env("PS1", "# ");
    }
    let err = cmd.exec();
    eprintln!("getty: cannot exec /bin/sh: {err}");
    std::process::exit(1);
}

pub fn getty_main(args: &[String]) -> i32 {
    let mut autologin: Option<String> = None;
    let mut tty = String::from("tty1");
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-a" | "--autologin" => {
                i += 1;
                if i < args.len() {
                    autologin = Some(args[i].clone());
                }
            }
            other if !other.starts_with('-') => tty = other.to_string(),
            _ => {}
        }
        i += 1;
    }

    if open_tty(&tty).is_none() {
        eprintln!("getty: cannot open /dev/{tty}");
        return 1;
    }
    sane_termios();

    print!("\n  LipOS 0.1  ·  musl + rust  ·  {tty}\n\n");
    use std::io::Write;
    let _ = std::io::stdout().flush();

    if let Some(user) = autologin {
        login_shell(&user);
    }

    // No password database yet: any known user with an empty password gets in.
    loop {
        print!("{tty} login: ");
        let _ = std::io::stdout().flush();
        let mut line = String::new();
        if std::io::stdin().read_line(&mut line).unwrap_or(0) == 0 {
            return 0;
        }
        let user = line.trim();
        if user.is_empty() {
            continue;
        }
        let passwd = std::fs::read_to_string("/etc/passwd").unwrap_or_default();
        let known = passwd
            .lines()
            .any(|l| l.split(':').next() == Some(user));
        if known {
            login_shell(user);
        }
        println!("login incorrect");
    }
}
