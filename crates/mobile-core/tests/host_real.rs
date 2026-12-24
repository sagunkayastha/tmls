//! A host's list, dialogs, messages and chats against a real sshd and tmux, with the made-up
//! Claude of `fake_claude.py`.

mod common;

use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;

use common::{Host, LIMIT, eventually};
use mobile_core::{
    ActError, Answer, Answered, Asking, ChatKind, CloseReason, HostLink, HostListener, HostState, SessionRow, SessionState,
};

#[derive(Default)]
struct Told {
    log: Vec<String>,
    states: Vec<HostState>,
    rows: Vec<SessionRow>,
}

#[derive(Default)]
struct App(Mutex<Told>, Condvar);

impl App {
    fn change(&self, f: impl FnOnce(&mut Told)) {
        f(&mut self.0.lock().unwrap());
        self.1.notify_all();
    }

    fn wait<T>(&self, what: &str, get: impl Fn(&Told) -> Option<T>) -> T {
        let (told, _) = self.1.wait_timeout_while(self.0.lock().unwrap(), LIMIT * 2, |t| get(t).is_none()).unwrap();
        get(&told).unwrap_or_else(|| panic!("no {what}; {:?}, {:?}, {:?}", told.states, told.rows, told.log))
    }

    fn row(&self, name: &str, state: SessionState) -> SessionRow {
        self.wait(name, |t| t.rows.iter().find(|r| r.name == name && r.state == state).cloned())
    }
}

impl HostListener for App {
    fn log(&self, line: String) {
        self.change(|t| t.log.push(line));
    }
    fn state(&self, state: HostState) {
        self.change(|t| t.states.push(state));
    }
    fn sessions(&self, rows: Vec<SessionRow>) {
        self.change(|t| t.rows = rows);
    }
}

fn start(host: &Host) -> (Arc<HostLink>, Arc<App>) {
    let app = Arc::new(App::default());
    (HostLink::start(host.accepted().login, app.clone()), app)
}

/// The exported functions need no runtime of their own
fn now<T>(work: impl Future<Output = T>) -> T {
    tokio::runtime::Builder::new_current_thread().build().unwrap().block_on(work)
}

#[test]
fn lists_and_answers_a_dialog() {
    let host = Host::new();
    host.claude("orders", "ask");
    host.claude("colour", "menu");
    let (link, app) = start(&host);
    let row = app.row("orders", SessionState::Waiting);
    assert_eq!((row.agent.as_deref(), row.title.as_deref()), (Some("claude"), Some("Split the orders table")));
    assert_eq!((row.reason.as_deref(), row.context), (Some("permission prompt"), Some(23)));
    assert_eq!(app.wait("shell", |t| t.rows.iter().find(|r| r.name == "work").cloned()).agent, None);

    let look = || now(link.look("orders".into(), row.pane.clone())).unwrap();
    let Asking::Permission { dialog } = look().asking else { panic!("{:?}\n{}", look(), host.screen("orders")) };
    assert_eq!(dialog.lines.join("\n"), "  make migrate ENV=staging \\\n    && make check ENV=staging\n  Migrate staging");

    // Another dialog than the one seen gets no key, nor does a number it does not have
    let mut other = dialog.clone();
    other.lines[0] = "  make tea".into();
    let answer = |seen, answer| now(link.answer("orders".into(), row.pane.clone(), seen, answer));
    assert_eq!(answer(other, Answer::Choice { number: 1 }), Ok(Answered::Changed));
    assert_eq!(answer(dialog.clone(), Answer::Choice { number: 4 }), Err(ActError::BadInput));
    // Nor does a message answer it
    assert_eq!(now(link.send("orders".into(), row.pane.clone(), "1".into())), Err(ActError::Asks));
    assert_eq!(now(link.interrupt("orders".into(), row.pane.clone())), Ok(false));
    assert_eq!(look().asking, Asking::Permission { dialog: dialog.clone() });

    assert_eq!(answer(dialog.clone(), Answer::Choice { number: 1 }), Ok(Answered::Done));
    assert!(host.screen("orders").contains("That worked."));
    assert_eq!(answer(dialog, Answer::Choice { number: 1 }), Ok(Answered::Changed));
    app.row("orders", SessionState::Done);
    link.set_front(Some("orders".into()));
    app.row("orders", SessionState::Idle);

    // A question the app does not read is for the terminal
    let menu = app.row("colour", SessionState::Waiting);
    assert_eq!(now(link.look("colour".into(), menu.pane)).unwrap().asking, Asking::Unclear);
}

#[test]
fn rejects_an_edit_and_stops_a_turn() {
    let host = Host::new();
    host.claude("greeting", "edit");
    host.claude("index", "work");
    let (link, app) = start(&host);
    let row = app.row("greeting", SessionState::Waiting);
    let Asking::Permission { dialog } = now(link.look("greeting".into(), row.pane.clone())).unwrap().asking else {
        panic!("{}", host.screen("greeting"))
    };
    assert_eq!(dialog.title, "Edit file");
    assert_eq!(dialog.lines, ["greeting.txt", "1 -Helo there", "1 +Hello there"]);
    assert_eq!(now(link.answer("greeting".into(), row.pane, dialog, Answer::No)), Ok(Answered::Done));
    assert!(host.screen("greeting").contains("Stopped."));

    let row = app.row("index", SessionState::Running);
    assert!(now(link.look("index".into(), row.pane.clone())).unwrap().working);
    assert_eq!(now(link.interrupt("index".into(), row.pane)), Ok(true));
    eventually("it stops", || host.screen("index").contains("Stopped."));
}

#[test]
fn sends_a_message_and_follows_the_chat() {
    let host = Host::new();
    host.claude("notes", "idle");
    let (link, app) = start(&host);
    let row = app.row("notes", SessionState::Idle);
    let chat = link.chat(row.chat.clone().unwrap());
    let items = now(chat.refresh()).unwrap().unwrap();
    let kinds: Vec<_> = items.iter().map(|item| item.kind).collect();
    assert_eq!(kinds, [ChatKind::User, ChatKind::Reply, ChatKind::Tool, ChatKind::Reply]);
    assert_eq!(items[2].output.as_deref(), Some("create table orders (id bigint);"));
    assert_eq!(now(chat.refresh()), Ok(None));

    let text = "Two lines, \"quotes\" and $(no command)\n漢字";
    assert_eq!(now(link.send("notes".into(), row.pane.clone(), text.into())), Ok(()));
    let mut last = Vec::new();
    eventually("the answer", || {
        last = now(chat.refresh()).unwrap().unwrap_or(std::mem::take(&mut last));
        last.last().is_some_and(|item| item.text.contains("You wrote"))
    });
    assert_eq!((last[4].kind, last[4].text.as_str()), (ChatKind::User, text));

    // A shell takes no messages, whatever it is asked
    assert_eq!(now(link.send("work".into(), None, "echo no".into())), Err(ActError::NoMessageBox));
    assert!(!host.screen("work").contains("no"));
    assert!(matches!(now(link.look("gone".into(), None)), Err(ActError::Failed { .. })));

    let log = app.0.lock().unwrap().log.join("\n");
    assert!(!log.contains("127.0.0.1") && !log.contains("notes") && !log.contains("KEY"), "{log}");
}

#[test]
fn a_dropped_connection_comes_back_by_itself() {
    let host = Host::new();
    let (link, app) = start(&host);
    app.wait("list", |t| t.states.contains(&HostState::Online).then_some(()));
    host.signal_serving("-KILL");
    app.wait("offline", |t| t.states.iter().any(|s| matches!(s, HostState::Offline { .. })).then_some(()));
    app.wait("online again", |t| (t.states.iter().filter(|s| **s == HostState::Online).count() == 2).then_some(()));

    // In the background it is quiet; back in front it notices the silent connection
    link.set_active(false);
    std::thread::sleep(Duration::from_millis(500));
    host.signal_serving("-STOP");
    link.set_active(true);
    app.wait("online after silence", |t| (t.states.iter().filter(|s| **s == HostState::Online).count() == 3).then_some(()));
    host.signal_serving("-KILL");
    link.close();
    eventually("the link lets go", || now(link.look("work".into(), None)) == Err(ActError::NotConnected));
}

#[test]
fn only_the_user_can_accept_a_host() {
    let host = Host::new();
    let app = Arc::new(App::default());
    let _link = HostLink::start(host.target(None).login, app.clone());
    app.wait("question", |t| {
        t.states.iter().any(|s| matches!(s, HostState::Stopped { reason: CloseReason::HostKeyUnknown { .. } })).then_some(())
    });
    assert!(app.0.lock().unwrap().rows.is_empty());
}

#[test]
fn reads_the_day_from_a_folder() {
    let host = Host::new();
    let day = host.dir.join("home/my day");
    std::fs::create_dir_all(&day).unwrap();
    let needs = r#"{"schema": 1, "data": {"items": [{"from": "blog", "text": "Publish the draft?"}]}}"#;
    std::fs::write(day.join("needs.json"), needs).unwrap();
    let (link, app) = start(&host);
    app.wait("list", |t| t.states.contains(&HostState::Online).then_some(()));
    let home = now(link.home("~/my day".into())).unwrap();
    assert_eq!(home.needs.items[0].title, "Publish the draft?");
    assert_eq!(home.failed.problem.as_deref(), Some("A file with timers is not in the folder"));
    let machine = r#"{"schema": 1, "data": {"timers": [{"name": "copy", "ok": false}]}}"#;
    std::fs::write(day.join("some machine.json"), machine).unwrap();
    let home = now(link.home("~/my day".into())).unwrap();
    assert_eq!((home.failed.items.len(), home.failed.problem, home.needs.items.len()), (1, None, 1));
    // No such folder: said, not an empty day
    assert!(now(link.home("/no/such".into())).unwrap().needs.problem.is_some());
    assert_eq!(now(link.home(" ".into())), Err(ActError::BadInput));
}
