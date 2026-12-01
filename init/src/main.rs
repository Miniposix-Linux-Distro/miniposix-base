//! PID 1: mounts the base filesystems, paints the boot screen to completion,
//! starts the unit files and then supervises everything forever.

mod fb;
mod svc;
mod sys;
mod unit;

use std::time::Duration;

fn main() {
    std::panic::set_hook(Box::new(|info| {
        sys::log(&format!("init: fatal: {info}"));
        sys::poweroff();
    }));

    if unsafe { libc::getpid() } != 1 {
        eprintln!("init: must be run as PID 1");
        std::process::exit(1);
    }

    // 1. Base filesystems first: /sys is where the framebuffer geometry lives.
    sys::mount_early();

    // 2. Hostname (cheap, and services may want it).
    let hostname = std::fs::read_to_string("/etc/hostname")
        .map(|s| s.trim().to_string())
        .unwrap_or_else(|_| "lipos".to_string());
    sys::set_hostname(&hostname);

    // 3. Take over the boot screen and repaint it from scratch, in case the
    //    kernel cleared the framebuffer while bringing up the console.
    let mut screen = fb::Screen::open();
    if let Some(s) = screen.as_mut() {
        s.paint(0.80);
    }

    // 4. Units.
    let plan = unit::order(unit::load_dir("/etc/services.d"));
    let before: Vec<_> = plan.iter().filter(|u| !u.after_splash).cloned().collect();
    let after: Vec<_> = plan.iter().filter(|u| u.after_splash).cloned().collect();

    let total = before.len().max(1) as f32;
    let mut reg = svc::Registry::new(plan.clone());

    for (i, u) in before.iter().enumerate() {
        if u.oneshot {
            reg.run_oneshot(u);
        } else if let Err(e) = reg.start(u) {
            sys::log(&format!("init: {}: {e}", u.name));
        }
        if let Some(s) = screen.as_mut() {
            s.paint(0.82 + 0.16 * ((i + 1) as f32 / total));
        }
    }

    // 5. Boot screen reaches 100 %, holds for a moment, then the console.
    //    The last stretch is animated: on a fast machine the whole boot takes
    //    well under a second, and a static frame would just flash.
    if let Some(mut s) = screen.take() {
        const STEPS: u32 = 20;
        for i in 0..=STEPS {
            let progress = 0.84 + (1.0 - 0.84) * (i as f32 / STEPS as f32);
            s.paint(progress);
            std::thread::sleep(Duration::from_millis(22));
        }
        std::thread::sleep(Duration::from_millis(120));
        s.hand_over_console();
    }

    // 6. Console units (getty) and supervision.
    for u in &after {
        if let Err(e) = reg.start(u) {
            sys::log(&format!("init: {}: {e}", u.name));
        }
    }

    sys::install_signal_handlers();
    reg.supervise();
}
