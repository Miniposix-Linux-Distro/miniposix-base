//! One static binary, many names: dispatched by the basename of argv[0].

mod cmd;
mod cmd2;
mod getty;
mod sh;

use std::path::Path;

fn main() {
    let mut args = std::env::args_os();
    let argv0 = args.next().unwrap_or_default();
    let name = Path::new(&argv0)
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let rest: Vec<String> = args
        .map(|s| s.to_string_lossy().into_owned())
        .collect();

    // `user <applet> args...` also works, which is handy while testing.
    let (applet, rest) = if name == "user" || name == "coreutils" {
        match rest.split_first() {
            Some((first, tail)) => (first.clone(), tail.to_vec()),
            None => {
                eprintln!("usage: user <applet> [args]");
                std::process::exit(2);
            }
        }
    } else {
        (name, rest)
    };

    match cmd::dispatch(&applet, &rest) {
        Some(code) => std::process::exit(code),
        None => {
            eprintln!("{applet}: unknown applet");
            std::process::exit(127);
        }
    }
}
