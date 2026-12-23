//! Against a real sshd and tmux, both throwaway: run as a normal user, on a free local port, with
//! keys made for the test. Needs /usr/sbin/sshd, ssh-keygen and tmux.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use mobile_core::{CloseReason, KeyPair, Listener, Session, Target, generate_key};

const LIMIT: Duration = Duration::from_secs(10);

struct Host {
    dir: PathBuf,
    port: u16,
    sshd: Child,
    key: KeyPair,
}

fn ok(command: &mut Command) -> String {
    let out = command.output().unwrap();
    assert!(out.status.success(), "{command:?}: {}", String::from_utf8_lossy(&out.stderr));
    String::from_utf8(out.stdout).unwrap().trim().to_string()
}

fn eventually(what: &str, mut check: impl FnMut() -> bool) {
    let start = Instant::now();
    while !check() {
        assert!(start.elapsed() < LIMIT, "waited too long: {what}");
        std::thread::sleep(Duration::from_millis(30));
    }
}

fn start_sshd(dir: &Path, port: u16) -> Child {
    let child = Command::new("/usr/sbin/sshd").args(["-D", "-e", "-f"]).arg(dir.join("sshd_config"))
        .stderr(fs::File::create(dir.join("sshd.log")).unwrap()).spawn().unwrap();
    eventually("sshd listens", || std::net::TcpStream::connect(("127.0.0.1", port)).is_ok());
    child
}

impl Host {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!("mobile-core-{}-{:?}", std::process::id(), std::thread::current().id()));
        fs::create_dir_all(dir.join("tmux")).unwrap();
        let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let key = generate_key("test".into()).unwrap();
        fs::write(dir.join("authorized_keys"), &key.public_key).unwrap();
        fs::write(dir.join("sshd_config"), format!(
            "Port {port}\nListenAddress 127.0.0.1\nHostKey {d}/hostkey\nHostKey {d}/hostkey_ecdsa\nPidFile none\nUsePAM no\nStrictModes no\n\
             AuthorizedKeysFile {d}/authorized_keys\nPasswordAuthentication no\nSetEnv TMUX_TMPDIR={d}/tmux\n", d = dir.display())).unwrap();
        host_key(&dir, "ed25519", "hostkey");
        host_key(&dir, "ecdsa", "hostkey_ecdsa");
        let sshd = start_sshd(&dir, port);
        let host = Self { dir, port, sshd, key };
        ok(host.tmux().args(["-f", "/dev/null", "new-session", "-d", "-s", "work", "-x", "80", "-y", "24", "env PS1='$ ' sh"]));
        host
    }

    fn tmux(&self) -> Command {
        let mut c = Command::new("tmux");
        c.env("TMUX_TMPDIR", self.dir.join("tmux")).env_remove("TMUX").arg("-u");
        c
    }

    fn target(&self, host_key: Option<String>) -> Target {
        Target {
            host: "127.0.0.1".into(),
            port: self.port,
            user: ok(Command::new("id").arg("-un")),
            session: "work".into(),
            private_key: self.key.private_key.clone(),
            host_key,
        }
    }

    fn accepted(&self) -> Target {
        self.target(Some(fs::read_to_string(self.dir.join("hostkey.pub")).unwrap()))
    }

    fn restart_sshd(&mut self) {
        self.sshd.kill().unwrap();
        self.sshd.wait().unwrap();
        self.sshd = start_sshd(&self.dir, self.port);
    }

    /// The sshd processes serving connections (a connection has a monitor and its child), as
    /// opposed to the listener
    fn serving(&self) -> Vec<String> {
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

    fn signal_serving(&self, signal: &str) {
        let serving = self.serving();
        assert!(!serving.is_empty());
        ok(Command::new("kill").arg(signal).args(serving));
    }

    fn log(&self) -> String {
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

fn host_key(dir: &Path, kind: &str, name: &str) {
    ok(Command::new("ssh-keygen").args(["-q", "-t", kind, "-N", "", "-C", "", "-f"]).arg(dir.join(name)));
}

#[derive(Default)]
struct Seen {
    log: Vec<String>,
    attached: bool,
    output: Vec<u8>,
    closed: Vec<CloseReason>,
}

#[derive(Default)]
struct Screen(Mutex<Seen>, Condvar);

impl Screen {
    fn change(&self, f: impl FnOnce(&mut Seen)) {
        f(&mut self.0.lock().unwrap());
        self.1.notify_all();
    }
    fn wait<T>(&self, what: &str, get: impl Fn(&Seen) -> Option<T>) -> T {
        let (seen, _) = self.1.wait_timeout_while(self.0.lock().unwrap(), LIMIT, |s| get(s).is_none()).unwrap();
        get(&seen).unwrap_or_else(|| panic!("no {what}; closed {:?}, log {:?}, output {:?}", seen.closed, seen.log, String::from_utf8_lossy(&seen.output)))
    }
    fn closed(&self) -> CloseReason {
        self.wait("end", |s| s.closed.first().cloned())
    }
    fn shows(&self, text: &str) {
        self.wait(text, |s| s.output.windows(text.len()).any(|w| w == text.as_bytes()).then_some(()));
    }
    fn is_attached(&self) {
        self.wait("attach", |s| s.attached.then_some(()));
    }
}

impl Listener for Screen {
    fn log(&self, line: String) {
        self.change(|s| s.log.push(line));
    }
    fn attached(&self) {
        self.change(|s| s.attached = true);
    }
    fn output(&self, data: Vec<u8>) {
        self.change(|s| s.output.extend(data));
    }
    fn closed(&self, reason: CloseReason) {
        self.change(|s| s.closed.push(reason));
    }
}

fn start(target: Target) -> (Arc<Session>, Arc<Screen>) {
    let screen = Arc::new(Screen::default());
    (Session::start(target, 80, 24, screen.clone()), screen)
}

#[test]
fn an_unknown_host_key_is_asked_for_and_then_pinned() {
    let host = Host::new();
    let (_session, screen) = start(host.target(None));
    let CloseReason::HostKeyUnknown { key, fingerprint } = screen.closed() else { panic!("not asked") };
    let shown = ok(Command::new("ssh-keygen").arg("-lf").arg(host.dir.join("hostkey.pub")));
    assert_eq!(shown.split(' ').nth(1).unwrap(), fingerprint);
    assert!(!screen.0.lock().unwrap().attached);
    assert!(!host.log().contains("Accepted"), "signed in before the answer");

    let (_session, screen) = start(host.target(Some(key)));
    screen.is_attached();
}

#[test]
fn a_changed_host_key_is_refused_before_signing_in() {
    let mut host = Host::new();
    let target = host.accepted();
    let old = ok(Command::new("ssh-keygen").arg("-lf").arg(host.dir.join("hostkey.pub")));
    for name in ["hostkey", "hostkey.pub"] {
        fs::remove_file(host.dir.join(name)).unwrap();
    }
    host_key(&host.dir, "ed25519", "hostkey");
    host.restart_sshd();
    let (_session, screen) = start(target);
    let CloseReason::HostKeyChanged { fingerprint, accepted } = screen.closed() else { panic!("not refused") };
    assert_eq!(old.split(' ').nth(1).unwrap(), accepted);
    assert_ne!(fingerprint, accepted);
    assert!(!host.log().contains("Accepted"));
}

#[test]
fn an_accepted_key_of_another_kind_is_not_a_change() {
    let host = Host::new();
    let ecdsa = fs::read_to_string(host.dir.join("hostkey_ecdsa.pub")).unwrap();
    let (_session, screen) = start(host.target(Some(ecdsa)));
    screen.is_attached();
}

#[test]
fn another_key_is_refused() {
    let host = Host::new();
    let mut target = host.accepted();
    target.private_key = generate_key("other".into()).unwrap().private_key;
    let (_session, screen) = start(target);
    assert_eq!(screen.closed(), CloseReason::KeyRefused);
}

#[test]
fn reads_writes_and_resizes() {
    let host = Host::new();
    let (session, screen) = start(host.accepted());
    screen.is_attached();
    session.write("printf '\\033[31mr%s\\033[0m │ 漢字\\n' ed\n".into());
    screen.shows("red");
    screen.shows("│ 漢字");
    let size = || ok(host.tmux().args(["list-clients", "-F", "#{client_width}x#{client_height}"]));
    assert_eq!(size(), "80x24");
    session.resize(132, 43);
    eventually("the new size", || size() == "132x43");
    session.check();
    session.write("echo still-$((40+2))\n".into());
    screen.shows("still-42");

    // Neither the log nor its order may leak or repeat anything
    let seen = screen.0.lock().unwrap();
    let log = seen.log.join("\n");
    assert!(!log.contains("127.0.0.1") && !log.contains("work") && !log.contains("KEY"), "{log}");
    assert!(seen.closed.is_empty());
}

#[test]
fn a_dropped_connection_reattaches_to_the_same_screen() {
    let host = Host::new();
    let (session, screen) = start(host.accepted());
    screen.is_attached();
    session.write("echo kept-$((40+2))\n".into());
    screen.shows("kept-42");
    host.signal_serving("-KILL");
    assert!(matches!(screen.closed(), CloseReason::Lost { .. }));

    let (_session, screen) = start(host.accepted());
    screen.shows("kept-42");
}

#[test]
fn a_silent_connection_is_noticed_by_a_check() {
    let host = Host::new();
    let (session, screen) = start(host.accepted());
    screen.is_attached();
    host.signal_serving("-STOP");
    let asked = Instant::now();
    session.check();
    assert!(matches!(screen.closed(), CloseReason::Lost { .. }));
    assert!(asked.elapsed() < Duration::from_secs(5));
    host.signal_serving("-KILL");
}

#[test]
fn ends_are_told_apart() {
    let host = Host::new();
    let mut none = host.accepted();
    none.session = "wor".into(); // a prefix must not match
    let (_s, screen) = start(none);
    assert_eq!(screen.closed(), CloseReason::Ended { status: Some(1) });

    let (_s, screen) = start(host.accepted());
    screen.is_attached();
    eventually("a client", || !ok(host.tmux().arg("list-clients")).is_empty());
    ok(host.tmux().args(["detach-client", "-s", "work"]));
    assert_eq!(screen.closed(), CloseReason::Ended { status: Some(0) });

    let (session, screen) = start(host.accepted());
    screen.is_attached();
    session.close();
    assert_eq!(screen.closed(), CloseReason::Closed);
    eventually("the host lets go", || ok(host.tmux().arg("list-clients")).is_empty());
    assert_eq!(screen.0.lock().unwrap().closed.len(), 1);

    let mut nobody = host.accepted();
    nobody.port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let (_s, screen) = start(nobody);
    assert!(matches!(screen.closed(), CloseReason::Unreachable { .. }));
}
