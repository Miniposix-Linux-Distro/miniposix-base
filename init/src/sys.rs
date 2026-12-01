//! Thin layer over libc: mounts, hostname, signals, shutdown.

use std::ffi::CString;
use std::sync::atomic::{AtomicBool, Ordering};

pub static SHUTDOWN: AtomicBool = AtomicBool::new(false);

extern "C" fn on_shutdown_signal(_sig: libc::c_int) {
    SHUTDOWN.store(true, Ordering::SeqCst);
}

pub fn log(msg: &str) {
    // PID1 gets /dev/console as fd 0/1/2 from the kernel.
    eprintln!("{msg}");
    let _ = std::io::Write::flush(&mut std::io::stderr());
}

pub fn shutdown_requested() -> bool {
    SHUTDOWN.load(Ordering::SeqCst)
}

pub fn install_signal_handlers() {
    unsafe {
        let mut sa: libc::sigaction = std::mem::zeroed();
        sa.sa_sigaction = on_shutdown_signal as usize;
        libc::sigemptyset(&mut sa.sa_mask);
        sa.sa_flags = 0; // no SA_RESTART: waitpid must return EINTR on signals
        libc::sigaction(libc::SIGTERM, &sa, std::ptr::null_mut());
        libc::sigaction(libc::SIGINT, &sa, std::ptr::null_mut());
    }
}

fn mount(src: &str, target: &str, fstype: &str, flags: libc::c_ulong, data: &str) {
    let src_c = CString::new(src).unwrap_or_default();
    let tgt_c = CString::new(target).unwrap_or_default();
    let fs_c = CString::new(fstype).unwrap_or_default();
    let data_c = CString::new(data).unwrap_or_default();
    let data_ptr: *const libc::c_char = if data.is_empty() {
        std::ptr::null()
    } else {
        data_c.as_ptr()
    };
    let rc = unsafe { libc::mount(src_c.as_ptr(), tgt_c.as_ptr(), fs_c.as_ptr(), flags, data_ptr as *const _) };
    if rc != 0 {
        let err = std::io::Error::last_os_error();
        if err.raw_os_error() != Some(libc::EBUSY) {
            log(&format!("init: mount {target}: {err}"));
        }
    }
}

pub fn is_mounted(target: &str) -> bool {
    let mounts = std::fs::read_to_string("/proc/mounts").unwrap_or_default();
    mounts
        .lines()
        .any(|l| l.split_whitespace().nth(1) == Some(target))
}

/// Mounts what PID1 needs before any service can run; the root filesystem
/// itself was already mounted by the kernel from `root=`.
pub fn mount_early() {
    for dir in ["/proc", "/sys", "/dev", "/dev/pts", "/run", "/tmp", "/mnt"] {
        let _ = std::fs::create_dir_all(dir);
    }
    mount("proc", "/proc", "proc", 0, "");
    mount("sysfs", "/sys", "sysfs", 0, "");
    if !is_mounted("/dev") {
        mount("devtmpfs", "/dev", "devtmpfs", 0, "");
    }
    let _ = std::fs::create_dir_all("/dev/pts");
    mount("devpts", "/dev/pts", "devpts", 0, "mode=0620,ptmxmode=0666");
    mount("tmpfs", "/run", "tmpfs", 0, "mode=0755");
    mount("tmpfs", "/tmp", "tmpfs", 0, "mode=1777");
}

pub fn set_hostname(name: &str) {
    let rc = unsafe { libc::sethostname(name.as_ptr() as *const libc::c_char, name.len()) };
    if rc == 0 {
        return;
    }
    // syscall refused: procfs is the same interface the kernel exposes.
    let err = std::io::Error::last_os_error();
    match std::fs::write("/proc/sys/kernel/hostname", format!("{name}\n")) {
        Ok(()) => {}
        Err(e) => log(&format!("init: hostname: {err} / {e}")),
    }
}

pub fn poweroff() -> ! {
    unsafe {
        libc::sync();
        libc::reboot(libc::RB_POWER_OFF);
    }
    std::process::exit(0)
}
