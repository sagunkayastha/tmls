//! A throwaway sshd and tmux: run as a normal user, on a free local port, with keys and a home
//! folder made for the test. Needs /usr/sbin/sshd, ssh-keygen, tmux and python3.
#![allow(dead_code)]

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use std::sync::atomic::{AtomicUsize, Ordering};

use mobile_core::{KeyPair, Login, Target, generate_key};

pub const LIMIT: Duration = Duration::from_secs(10);

pub struct Host {
    pub dir: PathBuf,
    pub port: u16,
    pub sshd: Child,
    pub key: KeyPair,
}

pub fn ok(command: &mut Command) -> String {
    let out = command.output().unwrap();
    assert!(out.status.success(), "{command:?}: {}", String::from_utf8_lossy(&out.stderr));
    String::from_utf8(out.stdout).unwrap().trim().to_string()
}

pub fn eventually(what: &str, mut check: impl FnMut() -> bool) {
    let start = Instant::now();
    while !check() {
        assert!(start.elapsed() < LIMIT, "waited too long: {what}");
        std::thread::sleep(Duration::from_millis(30));
    }
}

pub fn start_sshd(dir: &Path, port: u16) -> Child {
    let child = Command::new("/usr/sbin/sshd").args(["-D", "-e", "-f"]).arg(dir.join("sshd_config"))
        .stderr(fs::File::create(dir.join("sshd.log")).unwrap()).spawn().unwrap();
    eventually("sshd listens", || std::net::TcpStream::connect(("127.0.0.1", port)).is_ok());
    child
}

impl Host {
    pub fn new() -> Self {
        static MADE: AtomicUsize = AtomicUsize::new(0);
        let number = MADE.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("mobile-core-{}-{number}", std::process::id()));
        fs::create_dir_all(dir.join("tmux")).unwrap();
        fs::create_dir_all(dir.join("home")).unwrap();
        let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let key = generate_key("test".into()).unwrap();
        fs::write(dir.join("authorized_keys"), &key.public_key).unwrap();
        fs::write(dir.join("sshd_config"), format!(
            "Port {port}\nListenAddress 127.0.0.1\nHostKey {d}/hostkey\nHostKey {d}/hostkey_ecdsa\nPidFile none\nUsePAM no\nStrictModes no\n\
             AuthorizedKeysFile {d}/authorized_keys\nPasswordAuthentication no\nSetEnv TMUX_TMPDIR={d}/tmux HOME={d}/home PATH={d}/bin:{}\n", std::env::var("PATH").unwrap(), d = dir.display())).unwrap();
        host_key(&dir, "ed25519", "hostkey");
        host_key(&dir, "ecdsa", "hostkey_ecdsa");
        let sshd = start_sshd(&dir, port);
        let host = Self { dir, port, sshd, key };
        ok(host.tmux().args(["-f", "/dev/null", "new-session", "-d", "-s", "work", "-x", "80", "-y", "24", "env PS1='$ ' sh"]));
        host
    }

    pub fn tmux(&self) -> Command {
        let mut c = Command::new("tmux");
        c.env("TMUX_TMPDIR", self.dir.join("tmux")).env_remove("TMUX").arg("-u");
        c
    }

    pub fn target(&self, host_key: Option<String>) -> Target {
        let login = Login {
            host: "127.0.0.1".into(),
            second: None,
            port: self.port,
            user: ok(Command::new("id").arg("-un")),
            private_key: self.key.private_key.clone(),
            host_key,
            through: None,
        };
        Target { login, session: "work".into(), command: None }
    }

    pub fn accepted(&self) -> Target {
        self.target(Some(fs::read_to_string(self.dir.join("hostkey.pub")).unwrap()))
    }

    /// A session with the made-up Claude of `fake_claude.py` in it, which has drawn its screen: a
    /// list from before that has it as starting, so as done afterwards
    pub fn claude(&self, name: &str, start: &str) {
        let fake = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fake_claude.py");
        let home = self.dir.join("home");
        // Written last
        let ready = || fs::read_dir(home.join(".claude/sessions")).map_or(0, |files| {
            files.flatten().filter(|file| file.path().extension().is_some_and(|e| e == "json")).count()
        });
        let before = ready();
        ok(self.tmux().env("HOME", &home).args(["new-session", "-d", "-s", name, "-x", "90", "-y", "30"])
            .arg(format!("exec env HOME='{}' python3 '{fake}' {name} {start}", home.display())));
        eventually("the made-up Claude is ready", || ready() > before);
    }

    pub fn screen(&self, name: &str) -> String {
        ok(self.tmux().args(["capture-pane", "-p", "-t", &format!("={name}:")]))
    }

    pub fn restart_sshd(&mut self) {
        self.sshd.kill().unwrap();
        self.sshd.wait().unwrap();
        self.sshd = start_sshd(&self.dir, self.port);
    }

    /// The sshd processes serving connections (a connection has a monitor and its child), as
    /// opposed to the listener
    pub fn serving(&self) -> Vec<String> {
        let mut found = Vec::new();
        let mut parents = vec![self.sshd.id().to_string()];
        while let Some(parent) = parents.pop() {
            let out = Command::new("pgrep").args(["-P", &parent, "sshd"]).output().unwrap();
            let children = String::from_utf8(out.stdout).unwrap();
            parents.extend(children.lines().map(str::to_string));
            found.extend(children.lines().map(str::to_string));
        }
        found
    }

    /// Everything that runs on the connections
    pub fn running(&self) -> Vec<String> {
        let mut found = Vec::new();
        let mut parents = self.serving();
        while let Some(parent) = parents.pop() {
            let out = Command::new("pgrep").args(["-P", &parent]).output().unwrap();
            let children = String::from_utf8(out.stdout).unwrap();
            parents.extend(children.lines().map(str::to_string));
            found.extend(children.lines().map(str::to_string));
        }
        found
    }

    /// A program of this name that only fails
    pub fn without(&self, program: &str) {
        self.instead(program, "exit 127");
    }

    /// A program of this name that does this
    pub fn instead(&self, program: &str, script: &str) {
        fs::create_dir_all(self.dir.join("bin")).unwrap();
        let path = self.dir.join("bin").join(program);
        fs::write(&path, format!("#!/bin/sh\n{script}\n")).unwrap();
        ok(Command::new("chmod").arg("+x").arg(path));
    }

    pub fn signal_serving(&self, signal: &str) {
        let serving = self.serving();
        assert!(!serving.is_empty());
        ok(Command::new("kill").arg(signal).args(serving));
    }

    pub fn log(&self) -> String {
        fs::read_to_string(self.dir.join("sshd.log")).unwrap()
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        let _ = self.tmux().arg("kill-server").stderr(Stdio::null()).status();
        let _ = self.sshd.kill();
        let _ = self.sshd.wait();
    }
}

pub fn host_key(dir: &Path, kind: &str, name: &str) {
    ok(Command::new("ssh-keygen").args(["-q", "-t", kind, "-N", "", "-C", "", "-f"]).arg(dir.join(name)));
}

