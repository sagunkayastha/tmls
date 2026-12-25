//! Sessions that a program of their own runs: a Claude in a container, or on a computer that only
//! the host reaches. The host's file `~/.config/tmls/chat-hosts.json`, which tmls-web reads too,
//! names the program and the session here that is only a window to it:
//!
//! `{"nas": {"ssh": "nas-key", "run": "/srv/agents/boss", "main": "Boss", "replaces": ["desk:Boss"]}}`
//!
//! `run` is a line for the shell of the ssh host `ssh`, or of this host without one; `via` is the
//! computer that knows `ssh`, when it is not this one. Used of the program: `tmls-list`,
//! `tmls-record NAME ID follow BYTES`, `tmls-tmux NAME ARGS...`,
//! `tmls-put NAME FILE` and `tmls-attach NAME`.

use client_core::files::valid_session_id;
use client_core::{HostSnapshot, SessionInfo, Status};
use serde_json::Value;

use crate::connection::quote;
use crate::link::sh;

/// Prints the file, then after a NUL what this computer calls itself
pub(crate) const READ_CONFIG: &str = r#"cat "$HOME/.config/tmls/chat-hosts.json" 2>/dev/null; printf '\0'; uname -n"#;
/// So many answers may be missing before the session counts as gone quiet
const MISSES: u32 = 3;
/// How much of the end of a long conversation is read
const RECORD_BYTES: u64 = 8 << 20;
/// Reads a record from its stdin and prints it without the pictures; `loaded` after what was there
/// at the start. argv[1]: the bytes asked for.
const RECORD_FILTER: &str = r#"import re, sys
r, w = sys.stdin.buffer, sys.stdout.buffer
head, most = r.readline(), int(sys.argv[1])
w.write(head)
w.flush()
if not head.strip().isdigit():
    sys.exit()
size = int(head)
left = min(size, most)
if size > most:
    left -= len(r.readline())
if left <= 0:
    w.write(b"loaded\n")
    w.flush()
for line in iter(r.readline, b""):
    w.write(re.sub(rb'"data":"[A-Za-z0-9+/=]*"', b'"data":""', line))
    if left > 0:
        left -= len(line)
        if left <= 0:
            w.write(b"loaded\n")
    if left <= 0:
        w.flush()
"#;

/// One entry of the file
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Program {
    ssh: Option<String>,
    via: Option<String>,
    run: String,
    pub main: String,
    /// Names of sessions here that are only a window to it
    replaces: Vec<String>,
}

/// The usable entries of what [`READ_CONFIG`] printed
pub(crate) fn programs(printed: &str) -> Vec<Program> {
    let (text, here) = printed.split_once('\0').unwrap_or((printed, ""));
    let here = here.trim();
    // A Mac calls itself NAME.local: both that and NAME alone mean this computer
    let short = here.split('.').next().unwrap_or("");
    let is_here = |name: &str| name.eq_ignore_ascii_case(here) || name.eq_ignore_ascii_case(short);
    let Ok(Value::Object(entries)) = serde_json::from_str(text) else { return Vec::new() };
    // "-..." would reach ssh as an option
    let host = |name: &str| {
        name.starts_with(|c: char| c.is_alphanumeric() || c == '_')
            && name.chars().all(|c| c.is_alphanumeric() || "_.@-".contains(c))
    };
    entries
        .values()
        .filter_map(|entry| {
            let word = |key: &str| entry[key].as_str().filter(|word| !word.is_empty()).map(str::to_string);
            let (ssh, via) = (word("ssh"), word("via"));
            if ssh.iter().chain(&via).any(|name| !host(name)) || (via.is_some() && ssh.is_none()) {
                return None;
            }
            let replaces = entry["replaces"].as_array().into_iter().flatten().filter_map(|one| {
                let (on, name) = one.as_str()?.split_once(':')?;
                // The way there starts here, so `via` is a name for this computer or for the next one
                (is_here(on) || Some(on) == via.as_deref()).then(|| name.to_string())
            });
            Some(Program {
                run: word("run")?,
                main: word("main")?,
                replaces: replaces.collect(),
                via: via.filter(|via| !is_here(via)),
                ssh,
            })
        })
        .collect()
}

impl Program {
    /// `line` for the shell where the program is, as a line for this host's
    fn there(&self, line: &str, terminal: bool) -> String {
        let options = if terminal { " -t" } else { "" };
        let hop = |to: &String, line: String| {
            format!("ssh{options} -o BatchMode=yes -o ConnectTimeout=5 -o LogLevel=ERROR {} {}", quote(to), quote(&line))
        };
        let line = match &self.ssh {
            Some(ssh) => hop(ssh, line.to_string()),
            None => line.to_string(),
        };
        match &self.via {
            Some(via) => hop(via, line),
            None => line,
        }
    }

    pub fn list(&self) -> String {
        sh(&self.there(&format!("{} tmls-list", self.run), false))
    }

    /// `script`, in which `tmux` is the program's: it talks to the session's own server
    pub fn script(&self, script: &str) -> String {
        let tmux = format!("{} tmls-tmux {} \"$@\"", self.run, quote(&self.main));
        // Only load-buffer reads what the script is given
        let script = format!(
            "tmux() {{ [ \"$1\" != -u ] || shift; case $1 in load-buffer) {tmux};; *) {tmux} </dev/null;; esac; }}; {script}"
        );
        sh(&self.there(&sh(&script), false))
    }

    /// Prints `SIZE`, the end of the conversation, `loaded`, then each new line until its stdin ends;
    /// or `none`
    pub fn record(&self, id: &str) -> Option<String> {
        let read = format!("{} tmls-record {} {id} follow {RECORD_BYTES}", self.run, quote(&self.main));
        valid_session_id(id).then(|| {
            sh(&format!("{} | python3 -c {} {RECORD_BYTES}", self.there(&read, false), quote(RECORD_FILTER)))
        })
    }

    /// Writes stdin to a new file which the session can read, and prints its path there
    pub fn put(&self, name: &str) -> String {
        // The program takes no letters of other scripts
        let name: String = name.chars().map(|c| if c.is_ascii_alphanumeric() || "._-".contains(c) { c } else { '_' }).collect();
        sh(&self.there(&format!("{} tmls-put {} {}", self.run, quote(&self.main), quote(&name)), false))
    }

    /// Shows the session, in a terminal
    pub fn attach(&self) -> String {
        sh(&self.there(&format!("{} tmls-attach {}", self.run, quote(&self.main)), true))
    }
}

/// A program and what it last said about its session
#[derive(Clone)]
pub(crate) struct Elsewhere {
    pub program: Program,
    info: Option<SessionInfo>,
    misses: u32,
    /// It is in the list: what is done to a session of this name goes to the program
    pub shown: bool,
}

impl Elsewhere {
    pub fn new(program: Program) -> Self {
        Self { program, info: None, misses: 0, shown: false }
    }

    /// Takes the program's list, `None` when it gave none
    pub fn heard(&mut self, list: Option<HostSnapshot>) {
        let found = list.filter(|list| list.online)
            .and_then(|list| list.sessions.into_iter().find(|session| session.key.name == self.program.main));
        if found.is_some() {
            (self.info, self.misses) = (found, 0);
            return;
        }
        self.misses += 1;
        if let Some(info) = self.info.as_mut().filter(|_| self.misses >= MISSES) {
            // Whatever it did or asked then
            (info.status, info.reason) = (Status::Idle, None);
        }
    }

    pub fn has_chat(&self, id: &str) -> bool {
        self.shown && self.info.as_ref().is_some_and(|info| info.session_id.as_deref() == Some(id))
    }

    /// Puts the session into the host's list, in the place of the window to it
    pub fn put_into(&mut self, list: &mut HostSnapshot) {
        self.shown = false;
        let Some(info) = &self.info else { return };
        let windows = &self.program.replaces;
        let is_window = |session: &SessionInfo| session.key.host == info.key.host && windows.contains(&session.key.name);
        let place = list.sessions.iter().position(is_window).unwrap_or(list.sessions.len());
        if list.sessions.iter().any(|session| session.key == info.key && !is_window(session)) {
            // Another session here has the name: that one keeps it
            return;
        }
        list.sessions.insert(place, info.clone());
        let mut at = 0;
        list.sessions.retain(|session| {
            at += 1;
            at - 1 == place || !is_window(session)
        });
        self.shown = true;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_programs_of_the_file() {
        let read = |text: &str| programs(&format!("{text}\0desk.lan\n"));
        let found = read(r#"{"nas": {"via": "desk", "ssh": "nas-key", "run": "/srv/boss", "main": "Boss", "replaces": ["desk:Boss", "other:Tea"]}}"#);
        assert_eq!((found[0].via.as_deref(), &found[0].replaces[..]), (None, &["Boss".to_string()][..]));
        assert_eq!(found[0].there("ls", false), "ssh -o BatchMode=yes -o ConnectTimeout=5 -o LogLevel=ERROR 'nas-key' 'ls'");
        let whole = read(r#"{"nas": {"via": "Desk.lan", "ssh": "nas-key", "run": "boss", "main": "Boss", "replaces": ["desk.lan:Boss"]}}"#);
        assert_eq!((whole[0].via.as_deref(), &whole[0].replaces[..]), (None, &["Boss".to_string()][..]));
        let far = read(r#"{"nas": {"via": "hub", "ssh": "nas", "run": "boss", "main": "Boss"}}"#);
        assert!(far[0].there("ls", true).starts_with("ssh -t -o BatchMode=yes -o ConnectTimeout=5 -o LogLevel=ERROR 'hub' 'ssh -t "));
        for bad in ["", "{", "[]", r#"{"a": {"run": "x"}}"#, r#"{"a": {"run": "x", "main": "B", "ssh": "-oProxyCommand=x"}}"#,
            r#"{"a": {"run": "x", "main": "B", "via": "hub"}}"#] {
            assert_eq!(read(bad), [], "{bad}");
        }
    }
}
