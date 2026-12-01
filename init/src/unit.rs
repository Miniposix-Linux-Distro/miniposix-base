//! Unit files: a tiny INI dialect, `/etc/services.d/*.svc`.

use std::fs;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Restart {
    No,
    Always,
    OnFailure,
}

#[derive(Clone, Debug)]
pub struct Unit {
    pub name: String,
    pub description: String,
    pub after: Vec<String>,
    pub exec: Vec<String>,
    pub oneshot: bool,
    pub restart: Restart,
    /// Start only when this path exists (e.g. /dev/ttyS0).
    pub condition: Option<String>,
    /// Started after the boot screen is gone, so it can own the console.
    pub after_splash: bool,
}

fn split_words(s: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut has = false;
    let mut quote: Option<char> = None;
    for c in s.chars() {
        match (quote, c) {
            (Some(q), c) if c == q => quote = None,
            (Some(_), c) => {
                cur.push(c);
                has = true;
            }
            (None, '\'') | (None, '"') => {
                quote = Some(c);
                has = true;
            }
            (None, '\\') => {}
            (None, c) if c.is_whitespace() => {
                if has {
                    out.push(std::mem::take(&mut cur));
                    has = false;
                }
            }
            (None, c) => {
                cur.push(c);
                has = true;
            }
        }
    }
    if has {
        out.push(cur);
    }
    out
}

fn parse(name: &str, text: &str) -> Option<Unit> {
    let mut u = Unit {
        name: name.to_string(),
        description: String::new(),
        after: Vec::new(),
        exec: Vec::new(),
        oneshot: false,
        restart: Restart::No,
        condition: None,
        after_splash: false,
    };
    let mut section = String::new();

    for raw in text.lines() {
        let line = raw.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            section = line[1..line.len() - 1].trim().to_ascii_lowercase();
            continue;
        }
        let (key, value) = match line.split_once('=') {
            Some(kv) => kv,
            None => continue,
        };
        let key = key.trim().to_ascii_lowercase();
        let value = value.trim();
        match (section.as_str(), key.as_str()) {
            ("unit", "description") => u.description = value.to_string(),
            ("unit", "after") => u.after = split_words(value),
            ("unit", "type") => u.oneshot = value == "oneshot",
            ("unit", "restart") => {
                u.restart = match value {
                    "always" => Restart::Always,
                    "on-failure" => Restart::OnFailure,
                    _ => Restart::No,
                }
            }
            ("unit", "condition_path") => u.condition = Some(value.to_string()),
            ("unit", "stage") => u.after_splash = value == "console",
            ("service", "exec") => u.exec = split_words(value),
            _ => {}
        }
    }

    if u.exec.is_empty() {
        None
    } else {
        Some(u)
    }
}

/// Reads every `*.svc` in `dir`, sorted by name for deterministic behaviour.
pub fn load_dir(dir: &str) -> Vec<Unit> {
    let mut out = Vec::new();
    let entries = match fs::read_dir(dir) {
        Ok(e) => e,
        Err(e) => {
            crate::sys::log(&format!("init: cannot read {dir}: {e}"));
            return out;
        }
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().and_then(|s| s.to_str()) != Some("svc") {
            continue;
        }
        let name = path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default();
        let text = fs::read_to_string(&path).unwrap_or_default();
        match parse(&name, &text) {
            Some(u) => out.push(u),
            None => crate::sys::log(&format!("init: {name}: no [service] exec")),
        }
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// Stable topological order by `after`; unknown dependencies are ignored and
/// cycles degrade to name order instead of hanging the boot.
pub fn order(mut units: Vec<Unit>) -> Vec<Unit> {
    let mut out: Vec<Unit> = Vec::with_capacity(units.len());
    loop {
        if units.is_empty() {
            return out;
        }
        let done: Vec<String> = out.iter().map(|u| u.name.clone()).collect();
        let mut progressed = false;
        let mut i = 0;
        while i < units.len() {
            let ready = units[i]
                .after
                .iter()
                .all(|dep| done.iter().any(|d| d == dep) || !units.iter().any(|u| &u.name == dep));
            if ready {
                let u = units.remove(i);
                out.push(u);
                progressed = true;
            } else {
                i += 1;
            }
        }
        if !progressed {
            crate::sys::log("init: dependency cycle, falling back to name order");
            out.append(&mut units);
            return out;
        }
    }
}
