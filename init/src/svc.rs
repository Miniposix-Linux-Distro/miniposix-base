//! Service supervisor: start, reap, restart, shut down.

use crate::sys;
use crate::unit::{Restart, Unit};
use std::process::Command;
use std::time::Duration;

struct Running {
    name: String,
    pid: libc::pid_t,
    backoff: Duration,
}

pub struct Registry {
    units: Vec<Unit>,
    running: Vec<Running>,
}

impl Registry {
    pub fn new(units: Vec<Unit>) -> Self {
        Registry {
            units,
            running: Vec::new(),
        }
    }

    pub fn start(&mut self, u: &Unit) -> Result<(), String> {
        if let Some(cond) = &u.condition {
            if !std::path::Path::new(cond).exists() {
                return Ok(());
            }
        }
        let program = match u.exec.first() {
            Some(p) => p,
            None => return Ok(()),
        };
        let child = Command::new(program)
            .args(&u.exec[1..])
            .spawn()
            .map_err(|e| format!("{program}: {e}"))?;
        self.running.push(Running {
            name: u.name.clone(),
            pid: child.id() as libc::pid_t,
            backoff: Duration::from_millis(200),
        });
        Ok(())
    }

    /// Runs an `oneshot` unit and waits for it to finish.
    pub fn run_oneshot(&mut self, u: &Unit) {
        if self.start(u).is_err() {
            return;
        }
        let Some(pos) = self.running.iter().position(|r| r.name == u.name) else {
            return;
        };
        let pid = self.running[pos].pid;
        let mut status: libc::c_int = 0;
        loop {
            let rc = unsafe { libc::waitpid(pid, &mut status, 0) };
            if rc == pid || rc < 0 {
                break;
            }
        }
        self.running.retain(|r| r.pid != pid);
    }

    fn find(&self, name: &str) -> Option<&Unit> {
        self.units.iter().find(|u| u.name == name)
    }

    /// Blocks forever: reaps children, honours restart policy and shutdown signals.
    pub fn supervise(&mut self) -> ! {
        loop {
            if sys::shutdown_requested() {
                self.stop_all();
            }
            let mut status: libc::c_int = 0;
            let pid = unsafe { libc::waitpid(-1, &mut status, 0) };
            if pid < 0 {
                let err = std::io::Error::last_os_error();
                if err.raw_os_error() == Some(libc::EINTR) {
                    continue;
                }
                std::thread::sleep(Duration::from_millis(50));
                continue;
            }

            let Some(pos) = self.running.iter().position(|r| r.pid == pid) else {
                continue; // orphan, already reaped
            };
            let r = self.running.remove(pos);
            let exited_ok =
                libc::WIFEXITED(status) && libc::WEXITSTATUS(status) == 0;
            let unit = match self.find(&r.name) {
                Some(u) => u.clone(),
                None => continue,
            };
            let restart = match unit.restart {
                Restart::Always => true,
                Restart::OnFailure => !exited_ok,
                Restart::No => false,
            };
            if !restart {
                sys::log(&format!(
                    "init: {} exited (status {})",
                    r.name,
                    libc::WEXITSTATUS(status)
                ));
                continue;
            }
            std::thread::sleep(r.backoff.min(Duration::from_secs(5)));
            if let Err(e) = self.start(&unit) {
                sys::log(&format!("init: restart {}: {e}", unit.name));
            }
        }
    }

    fn stop_all(&mut self) -> ! {
        for r in &self.running {
            unsafe { libc::kill(r.pid, libc::SIGTERM) };
        }
        std::thread::sleep(Duration::from_millis(300));
        for r in &self.running {
            unsafe { libc::kill(r.pid, libc::SIGKILL) };
        }
        sys::log("init: poweroff");
        sys::poweroff();
    }
}
