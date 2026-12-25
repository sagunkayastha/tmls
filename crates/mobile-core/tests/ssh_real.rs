//! The terminal against a real sshd and tmux.

mod common;

use std::fs;
use std::process::Command;
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use common::{Host, LIMIT, eventually, host_key, ok};
use mobile_core::{CloseReason, Jump, Listener, Session, Target, generate_key};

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
    target.login.private_key = generate_key("other".into()).unwrap().private_key;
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
    nobody.login.port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let (_s, screen) = start(nobody);
    assert!(matches!(screen.closed(), CloseReason::Unreachable { .. }));
}

#[test]
fn the_second_address_is_used_when_the_first_does_not_answer() {
    let host = Host::new();
    let mut target = host.accepted();
    target.login.host = "127.0.0.2".into();
    target.login.second = Some("127.0.0.1".into());
    let (_session, screen) = start(target);
    screen.is_attached();
}

/// Away from home, with a stranger's computer at the address the host has at home. Only Linux
/// answers at all of 127.0.0.0/8.
#[cfg(target_os = "linux")]
#[test]
fn a_stranger_at_the_first_address_gets_nothing() {
    let host = Host::new();
    let mut stranger = Host::new();
    let config = fs::read_to_string(stranger.dir.join("sshd_config")).unwrap()
        .replace(&format!("Port {}\n", stranger.port), &format!("Port {}\n", host.port))
        .replace("ListenAddress 127.0.0.1", "ListenAddress 127.0.0.2");
    fs::write(stranger.dir.join("sshd_config"), config).unwrap();
    stranger.port = host.port;
    stranger.restart_sshd();
    let port = host.port;
    eventually("the stranger listens", || std::net::TcpStream::connect(("127.0.0.2", port)).is_ok());

    let mut target = host.accepted();
    target.login.host = "127.0.0.2".into();
    target.login.second = Some("127.0.0.1".into());
    let (session, screen) = start(target.clone());
    screen.is_attached();
    session.close();

    // The host itself is gone: no alarm about its key, the app goes on trying
    drop(host);
    let (_session, screen) = start(target.clone());
    let CloseReason::Unreachable { detail } = screen.closed() else { panic!("not unreachable") };
    assert!(detail.contains("another computer"), "{detail}");

    // Without a second address it is the warning it always was
    target.login.second = None;
    let (_session, screen) = start(target);
    assert!(matches!(screen.closed(), CloseReason::HostKeyChanged { .. }));
    let log = stranger.log();
    assert!(!log.contains("Accepted") && !log.contains("publickey"), "{log}");
}

/// The first who connects gets no answer for 3 s, as a device that is not in the host's network;
/// those after it reach the host's `port`
fn answers_the_second(port: u16) -> u16 {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let own = listener.local_addr().unwrap().port();
    std::thread::spawn(move || {
        let first = listener.accept().unwrap();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_secs(3));
            drop(first);
        });
        for from in listener.incoming().flatten() {
            let to = std::net::TcpStream::connect(("127.0.0.1", port)).unwrap();
            for (mut from, mut to) in [(from.try_clone().unwrap(), to.try_clone().unwrap()), (to, from)] {
                std::thread::spawn(move || std::io::copy(&mut from, &mut to).map(|_| to.shutdown(std::net::Shutdown::Both)));
            }
        }
    });
    own
}

#[test]
fn another_computer_passes_the_connection_on() {
    let (between, host) = (Host::new(), Host::new());
    fs::copy(between.dir.join("authorized_keys"), host.dir.join("authorized_keys")).unwrap();
    let login = between.accepted().login;
    let mut target = host.accepted();
    target.login.private_key = login.private_key;
    target.login.port = answers_the_second(host.port);
    target.login.through =
        Some(Jump { host: login.host, second: None, port: login.port, user: login.user, host_key: login.host_key });
    let (session, screen) = start(target.clone());
    screen.is_attached();
    assert!(between.log().contains("Accepted") && host.log().contains("Accepted"));
    session.close();
    assert_eq!(screen.closed(), CloseReason::Closed);
    eventually("both let go", || between.serving().is_empty() && host.serving().is_empty());

    // The host's key counts, whoever passes the connection on
    let mut wrong = target.clone();
    wrong.login.port = answers_the_second(host.port);
    wrong.login.host_key = Some(fs::read_to_string(between.dir.join("hostkey.pub")).unwrap());
    let (_s, screen) = start(wrong);
    assert!(matches!(screen.closed(), CloseReason::HostKeyChanged { .. }));

    // A computer in between that is not known is not used
    let before = between.log().matches("Accepted").count();
    target.login.port = answers_the_second(host.port);
    target.login.through.as_mut().unwrap().host_key = None;
    let (_s, screen) = start(target);
    assert!(matches!(screen.closed(), CloseReason::Unreachable { .. }));
    assert_eq!(between.log().matches("Accepted").count(), before);
}
