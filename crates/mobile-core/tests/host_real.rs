//! A host's list, dialogs, messages and chats against a real sshd and tmux, with the made-up
//! Claude of `fake_claude.py`.

mod common;

use std::process::{Command, Stdio};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;

use common::{Host, LIMIT, eventually, ok};
use mobile_core::{
    ActError, Answer, Answered, Asking, ChatKind, CloseReason, HostLink, HostListener, HostState, SessionRow, SessionState,
};

#[derive(Default)]
struct Told {
    log: Vec<String>,
    states: Vec<HostState>,
    rows: Vec<SessionRow>,
    writing: Vec<(String, String)>,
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
    fn writing(&self, name: String, text: String) {
        self.change(|t| t.writing.push((name, text)));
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
    assert_eq!(dialog.lines.join("\n"), "Migrate staging\nmake migrate ENV=staging \\\n  && make check ENV=staging");

    // Another dialog than the one seen gets no key, nor does a number it does not have
    let mut other = dialog.clone();
    other.lines[1] = "make tea".into();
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

    // Words that stand in the box stay there, alone
    let type_in = |keys: &[&str]| ok(host.tmux().args(["send-keys", "-t", "=notes:"]).args(keys));
    eventually("the box", || host.screen("notes").contains("Noted.\n"));
    type_in(&["-l", "half a thought"]);
    eventually("the draft", || host.screen("notes").contains("❯ half a thought"));
    assert_eq!(now(link.send("notes".into(), row.pane.clone(), "More".into())), Err(ActError::Draft { held: "half a thought".into() }));
    assert!(host.screen("notes").contains("❯ half a thought") && !host.screen("notes").contains("More"));

    // A shell takes no messages, whatever it is asked
    assert_eq!(now(link.send("work".into(), None, "echo no".into())), Err(ActError::NoMessageBox));
    assert!(!host.screen("work").contains("no"));
    assert!(matches!(now(link.look("gone".into(), None)), Err(ActError::Failed { .. })));

    let log = app.0.lock().unwrap().log.join("\n");
    assert!(!log.contains("127.0.0.1") && !log.contains("notes") && !log.contains("KEY"), "{log}");
}

#[test]
fn a_message_goes_out_while_claude_works_but_never_answers_a_question() {
    let host = Host::new();
    host.claude("index", "work");
    let (link, app) = start(&host);
    let row = app.row("index", SessionState::Running);
    let chat = link.chat(row.chat.clone().unwrap());
    let mut items = now(chat.refresh()).unwrap().unwrap();
    assert_eq!(now(link.send("index".into(), row.pane.clone(), "Also the\ndrawings".into())), Ok(()));
    eventually("the message in the chat", || {
        items = now(chat.refresh()).unwrap().unwrap_or(std::mem::take(&mut items));
        items.iter().any(|item| item.kind == ChatKind::User && item.text == "Also the\ndrawings")
    });
    assert_eq!(app.row("index", SessionState::Running).name, "index");

    // A question comes up between the words and the Enter: the Enter would say yes to it
    let sent = now(link.send("index".into(), row.pane.clone(), "Ask me".into()));
    assert_eq!(sent, Err(ActError::Draft { held: "Ask me".into() }));
    assert!(host.screen("index").contains("Do you want to proceed?"), "{}", host.screen("index"));
    assert_eq!(now(link.send("index".into(), row.pane.clone(), "More".into())), Err(ActError::Asks));
}

/// How long [`mobile_core::Chat::changed`] waits, if it ends within `limit`
fn waits(chat: &Arc<mobile_core::Chat>, limit: Duration) -> Option<Duration> {
    let (chat, start) = (chat.clone(), std::time::Instant::now());
    let (tell, told) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        now(chat.changed());
        let _ = tell.send(start.elapsed());
    });
    told.recv_timeout(limit).ok()
}

#[test]
fn the_host_tells_what_changed() {
    let host = Host::new();
    host.claude("notes", "idle");
    let (link, app) = start(&host);
    let row = app.row("notes", SessionState::Idle);
    app.wait("watcher", |t| t.log.iter().any(|l| l == "watching").then_some(()));
    let chat = link.chat(row.chat.clone().unwrap());
    now(chat.refresh()).unwrap().unwrap();
    // The watcher says once that it has the chat now, then nothing while nothing happens
    while waits(&chat, Duration::from_secs(4)).is_some() {
        assert_eq!(now(chat.refresh()), Ok(None));
    }
    // Somebody still waits (the call above); a reading does not wait for them
    let start = std::time::Instant::now();
    assert_eq!(now(chat.refresh()), Ok(None));
    assert!(start.elapsed() < Duration::from_secs(1), "{:?}", start.elapsed());

    assert_eq!(now(link.send("notes".into(), row.pane.clone(), "Hello".into())), Ok(()));
    let waited = waits(&chat, Duration::from_secs(3)).expect("told of the message");
    assert!(waited < Duration::from_secs(2), "{waited:?}");
    assert!(now(chat.refresh()).unwrap().is_some());

    // Nobody read along so far
    assert!(app.0.lock().unwrap().writing.is_empty());
    app.row("notes", SessionState::Done);
    link.read_along(vec!["notes".into()]);
    assert_eq!(now(link.send("notes".into(), row.pane.clone(), "Again".into())), Ok(()));
    let told = app.wait("the reply as it is written, then its end", |t| {
        t.writing.last().is_some_and(|(_, text)| text.is_empty()).then_some(t.writing.clone())
            .filter(|told| told.iter().any(|(_, text)| text == "You wrote 5 characters. Noted."))
    });
    assert!(told.iter().all(|(name, _)| name == "notes"));
    assert!(told.iter().any(|(_, text)| text == "You wrote" || text == "You wrote 5" || text == "You"), "{told:?}");

    // A new session shows by itself, and nothing of the watcher stays behind
    ok(host.tmux().args(["new-session", "-d", "-s", "later", "sh"]));
    app.wait("new session", |t| t.rows.iter().any(|r| r.name == "later").then_some(()));
    let running = host.running();
    assert!(!running.is_empty());
    link.close();
    eventually("the watcher ends", || {
        running.iter().all(|pid| !Command::new("kill").args(["-0", pid]).stderr(Stdio::null()).status().unwrap().success())
    });
}

#[test]
fn a_host_without_python_is_asked_instead() {
    let host = Host::new();
    host.claude("notes", "idle");
    host.without("python3");
    let (link, app) = start(&host);
    let row = app.row("notes", SessionState::Idle);
    app.wait("word about it", |t| t.log.iter().any(|l| l.starts_with("no watcher")).then_some(()));
    let chat = link.chat(row.chat.clone().unwrap());
    now(chat.refresh()).unwrap().unwrap();
    for _ in 0..2 {
        assert!(waits(&chat, Duration::from_secs(4)).is_some());
        assert_eq!(now(chat.refresh()), Ok(None));
    }
    assert!(!app.0.lock().unwrap().log.iter().any(|l| l == "watching"));
}

/// On a busy Mac `ps` or tmux may not come back for a long time
#[test]
fn a_program_that_hangs_does_not_stop_the_list() {
    let host = Host::new();
    let (link, app) = start(&host);
    app.wait("watcher", |t| t.log.iter().any(|l| l == "watching").then_some(()));
    host.instead("ps", "exec sleep 600");
    assert_eq!(now(link.start_session("~".into(), Some("fresh".into()), vec![])), Ok("fresh".into()));
    let since = std::time::Instant::now();
    let listed = || app.0.lock().unwrap().rows.iter().any(|r| r.name == "fresh");
    while !listed() && since.elapsed() < Duration::from_secs(70) {
        std::thread::sleep(Duration::from_millis(100));
    }
    assert!(listed() && since.elapsed() < Duration::from_secs(9), "{:?}, {:?}", since.elapsed(), app.0.lock().unwrap().log);
    app.wait("word about it", |t| t.log.iter().any(|l| l == "the host is slow: ps").then_some(()));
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
fn reads_the_files_of_a_group() {
    let host = Host::new();
    let folder = host.dir.join("home/my group");
    std::fs::create_dir_all(&folder).unwrap();
    let write = |name: &str, text: &str| std::fs::write(folder.join(name), text).unwrap();
    write("waiting.json", r#"{"schema": 1, "data": {"items": [{"title": "Publish the draft?"}]}}"#);
    write("results.json", r#"{"schema": 1, "data": {"items": [{"title": "Map"}, {"title": "Table"}]}}"#);
    let (link, app) = start(&host);
    app.wait("list", |t| t.states.contains(&HostState::Online).then_some(()));
    let files = now(link.group_files("~/my group".into())).unwrap();
    assert_eq!((files.waiting.items[0].title.as_str(), files.results.items.len()), ("Publish the draft?", 2));
    assert_eq!((files.running.problem.as_deref(), files.failed.items.len()), (Some("no file"), 0));
    // No such folder: said, not an empty group
    assert!(now(link.group_files("/no/such".into())).unwrap().waiting.problem.is_some());
    assert_eq!(now(link.group_files(" ".into())), Err(ActError::BadInput));
}

#[test]
fn reads_the_files_of_a_session() {
    let host = Host::new();
    let folder = host.dir.join("home/my shop");
    std::fs::create_dir_all(folder.join("notes")).unwrap();
    std::fs::write(folder.join("notes/it's a plan.md"), "# Plan\n").unwrap();
    std::fs::write(folder.join("notes/plan.md"), "# Plan\n").unwrap();
    let bytes: Vec<u8> = (0..=255).cycle().take(3000).collect();
    std::fs::write(folder.join("map.png"), &bytes).unwrap();
    std::os::unix::fs::symlink("/nowhere", folder.join("broken")).unwrap();
    let (link, app) = start(&host);
    app.wait("list", |t| t.states.contains(&HostState::Online).then_some(()));
    let folder = folder.to_str().unwrap().to_string();
    let name = now(link.host_name()).unwrap();
    assert!(!name.is_empty() && !name.contains(['.', '\n']), "{name:?}");

    let named = vec!["~/my shop/map.png".into(), format!("{folder}/notes/it's a plan.md"), "/no/such.txt".into(), folder.clone()];
    let files = now(link.session_files("no-session".into(), None, named)).unwrap();
    assert_eq!(files.len(), 2, "{files:?}");
    let on_list = files.iter().find(|f| f.path.ends_with("/map.png")).unwrap();
    assert_eq!((on_list.size, on_list.modified > 1_700_000_000), (3000, true));

    let map = now(link.find_file("no-session".into(), "~/my shop/map.png".into())).unwrap();
    assert_eq!((map.path.as_str(), map.size, map.folder), (on_list.path.as_str(), 3000, false));
    assert_eq!(now(link.find_file("no-session".into(), "/no/such.txt".into())), Err(ActError::NotThere));

    // In pieces, every byte as it is
    let mut read = now(link.read_file(map.path.clone(), 0, 2000)).unwrap();
    read.extend(now(link.read_file(map.path, 2000, 2000)).unwrap());
    assert_eq!(read, bytes);
    assert!(now(link.read_file("/no/such.txt".into(), 0, 10)).is_err());
}

/// A Claude on another tmux server, which only a program of its own reaches, over a made-up ssh
fn boss(host: &Host) {
    use std::os::unix::fs::PermissionsExt;
    let d = host.dir.display().to_string();
    let far = host.dir.join("far");
    std::fs::create_dir_all(&far).unwrap();
    std::fs::create_dir_all(host.dir.join("bin")).unwrap();
    std::fs::create_dir_all(host.dir.join("home/.config/tmls")).unwrap();
    let program = |path: std::path::PathBuf, text: String| {
        std::fs::write(&path, text).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    };
    // Its last word is a line for the shell there; the word before it is the host
    program(host.dir.join("bin/ssh"), format!("#!/bin/bash\n[ \"${{@: -2:1}}\" = nas-key ] || exit 255\ncd '{d}/far' && exec bash -c \"${{@: -1}}\"\n"));
    program(far.join("boss"), format!(r#"#!/bin/bash
[ ! -e '{d}/far/off' ] || exit 1
export HOME='{d}/far' TMUX_TMPDIR='{d}/tmux'; t() {{ tmux -L far -u "$@"; }}
case $1 in
tmls-list) date +%s; t list-windows -a -F '#{{session_name}}:#{{session_windows}}:#{{session_attached}}:#{{window_activity}}'; echo ---; cat "$HOME"/.claude/sessions/*.json; echo ;;
tmls-tmux) [ "$2" = Boss ] && t "${{@:3}}" ;;
tmls-record) f=$HOME/.claude/projects/made-up/$3.jsonl; n=$(wc -c <"$f"); echo $n; tail -c "$5" -f "$f" & cat >/dev/null; kill $! ;;
tmls-put) cat > "{d}/far/$3"; echo "{d}/far/$3" ;;
tmls-attach) exec tmux -L far -u attach -t "=$2" ;;
esac
"#));
    let fake = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fake_claude.py");
    ok(host.tmux().env("HOME", &far).args(["-L", "far", "-f", "/dev/null", "new-session", "-d", "-s", "Boss", "-x", "90", "-y", "30"])
        .arg(format!("exec env HOME='{}' python3 '{fake}' Boss ask", far.display())));
    eventually("the far Claude is ready", || far.join(".claude/sessions").read_dir().is_ok_and(|files| files.count() > 0));
    let name = ok(Command::new("uname").arg("-n"));
    std::fs::write(host.dir.join("home/.config/tmls/chat-hosts.json"),
        format!(r#"{{"nas": {{"via": "{name}", "ssh": "nas-key", "run": "'{d}/far/boss'", "main": "Boss", "replaces": ["{name}:work"]}}}}"#)).unwrap();
}

#[test]
fn a_session_elsewhere_is_like_the_others() {
    let host = Host::new();
    boss(&host);
    host.claude("notes", "idle");
    let far = |args: &[&str]| ok(host.tmux().args(["-L", "far"]).args(args));
    let screen = || far(&["capture-pane", "-p", "-t", "=Boss:"]);
    let (link, app) = start(&host);
    let row = app.row("Boss", SessionState::Waiting);
    assert_eq!((row.agent.as_deref(), row.title.as_deref()), (Some("claude"), Some("Split the orders table")));
    let names = |told: &Told| told.rows.iter().map(|r| r.name.clone()).collect::<Vec<_>>();
    // In the place of the window to it
    app.wait("both", |t| names(t).contains(&"notes".into()).then_some(()));
    assert!(!names(&app.0.lock().unwrap()).contains(&"work".into()), "{:?}", names(&app.0.lock().unwrap()));

    let chat = link.chat(row.chat.clone().unwrap());
    let mut items = now(chat.refresh()).unwrap().unwrap();
    assert_eq!((items[0].kind, items.len()), (ChatKind::User, 6));
    assert_eq!(now(chat.refresh()), Ok(None));

    let Asking::Permission { dialog } = now(link.look("Boss".into(), row.pane.clone())).unwrap().asking else { panic!("{}", screen()) };
    let mut other = dialog.clone();
    other.lines[1] = "make tea".into();
    let answer = |seen| now(link.answer("Boss".into(), row.pane.clone(), seen, Answer::Choice { number: 1 }));
    assert_eq!(answer(other), Ok(Answered::Changed));
    assert_eq!(now(link.send("Boss".into(), row.pane.clone(), "1".into())), Err(ActError::Asks));
    assert_eq!(answer(dialog), Ok(Answered::Done));
    assert!(screen().contains("That worked."));
    app.wait("done", |t| t.rows.iter().any(|r| r.name == "Boss" && r.state != SessionState::Waiting).then_some(()));

    let text = "It's two lines, \"quotes\" and $(no command);\n漢字;";
    assert_eq!(now(link.send("Boss".into(), row.pane.clone(), text.into())), Ok(()));
    eventually("the answer", || {
        items = now(chat.refresh()).unwrap().unwrap_or(std::mem::take(&mut items));
        items.last().is_some_and(|item| item.text.contains("You wrote"))
    });
    assert!(items.iter().any(|item| item.kind == ChatKind::User && item.text == text), "{items:?}");

    // Its own program runs it: it is not ended from here, and its name is taken
    assert_eq!(now(link.end_session("Boss".into())), Err(ActError::Elsewhere));
    assert!(matches!(now(link.start_session("~".into(), Some("Boss".into()), Vec::new())), Err(ActError::Refused { .. })));

    // Words that stand in the box stay there, alone
    eventually("the box", || screen().contains("Noted.\n"));
    far(&["send-keys", "-t", "=Boss:", "-l", "half a thought"]);
    eventually("the draft", || screen().contains("❯ half a thought"));
    assert_eq!(now(link.send("Boss".into(), row.pane.clone(), "More".into())), Err(ActError::Draft { held: "half a thought".into() }));
    assert!(screen().contains("❯ half a thought") && !screen().contains("More"));
    let path = now(link.put_file("Boss".into(), "Ü.png".into(), vec![7; 9])).unwrap();
    assert!(path.contains("/far/") && std::fs::read(&path).unwrap() == [7; 9], "{path}");
    // A path of its is not looked up here
    assert_eq!(now(link.find_file("Boss".into(), "/etc/hostname".into())), Err(ActError::Elsewhere));
    assert!(row.attach.as_deref().is_some_and(|line| line.contains("tmls-attach")));

    // Gone: its chat stays, it waits for nobody, the host goes on
    std::fs::write(host.dir.join("far/off"), "").unwrap();
    assert!(matches!(now(link.look("Boss".into(), None)), Err(ActError::Failed { .. })));
    let running = host.running();
    link.close();
    eventually("nothing stays behind", || {
        running.iter().all(|pid| !Command::new("kill").args(["-0", pid]).stderr(Stdio::null()).status().unwrap().success())
    });
    let _ = host.tmux().args(["-L", "far", "kill-server"]).status();
    let log = app.0.lock().unwrap().log.join("\n");
    assert!(!log.contains("Boss") && !log.contains("nas"), "{log}");
}

#[test]
fn a_file_of_this_device_goes_to_the_host() {
    let host = Host::new();
    let (link, app) = start(&host);
    app.wait("shell", |t| t.rows.iter().any(|r| r.name == "work").then_some(()));
    let data: Vec<u8> = (0..5_000_000u32).map(|n| (n % 251) as u8).collect();
    let put = |name: &str, data: Vec<u8>| now(link.put_file("work".into(), name.into(), data));
    let path = put("My photo.JPG", data.clone()).unwrap();
    assert!(path.starts_with(&host.dir.join("home/.cache/tmls/images").display().to_string()) && path.ends_with("-My_photo.jpg"), "{path}");
    assert!(std::fs::read(&path).unwrap() == data);
    assert_ne!(put("My photo.JPG", vec![1]).unwrap(), path);
    assert_eq!(put("empty", Vec::new()), Err(ActError::BadInput));
}

#[test]
fn starts_and_ends_a_session() {
    let host = Host::new();
    let home = host.dir.join("home");
    for folder in ["shop/my.app", "shop/b", ".hidden"] {
        std::fs::create_dir_all(home.join(folder)).unwrap();
    }
    std::fs::create_dir_all(home.join(".config/tmls")).unwrap();
    std::fs::write(home.join(".config/tmls/agent-presets.json"), r#"{"zed": ["zed", "--now"], "all": ["claude", "--all"]}"#).unwrap();
    std::fs::write(home.join(".claude.json"),
        format!(r#"{{"projects": {{"{}/shop": {{"hasTrustDialogAccepted": true}}}}}}"#, home.display())).unwrap();
    let (link, app) = start(&host);
    app.wait("shell", |t| t.rows.iter().any(|r| r.name == "work").then_some(()));

    let places = now(link.places()).unwrap();
    assert_eq!(places.folders[0].path, "~");
    assert!(places.folders.iter().any(|f| f.path == "~/shop" && f.trusted == Some(true)), "{:?}", places.folders);
    assert_eq!(places.starters.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(), ["zed", "all", "claude", "codex", "opencode", "shell"]);
    assert_eq!(now(link.folders_in("~".into())), Ok(vec!["shop".to_string()]));
    assert_eq!(now(link.folders_in("~/shop".into())), Ok(vec!["b".to_string(), "my.app".to_string()]));

    let new = |folder: &str, name: Option<&str>, command: &[&str]| {
        now(link.start_session(folder.into(), name.map(Into::into), command.iter().map(|w| w.to_string()).collect()))
    };
    // Its name comes from the folder, and a second one gets a number
    assert_eq!(new("~/shop/my.app", None, &["printf", "%s ", "it's", "$HOME"]), Ok("my-app".into()));
    assert_eq!(new("~/shop/my.app", None, &[]), Ok("my-app-2".into()));
    app.wait("both", |t| ["my-app", "my-app-2"].iter().all(|n| t.rows.iter().any(|r| r.name == *n)).then_some(()));
    eventually("the command as it was given", || host.screen("my-app").lines().any(|line| line.starts_with("it's $HOME")));
    assert_eq!(ok(host.tmux().args(["display-message", "-p", "-t", "=my-app:", "#{pane_current_path}"])),
        home.join("shop/my.app").canonicalize().unwrap().display().to_string());
    let refused = |why: &str| Err(ActError::Refused { why: why.into() });
    assert_eq!(new("~", Some("work"), &[]), refused("a session named work already exists"));
    assert_eq!(new("~/none", Some("x"), &[]), refused("no such folder: ~/none"));
    assert_eq!(new("~", Some("a:b"), &[]), refused("names can't contain : or ."));

    assert_eq!(now(link.end_session("my-app".into())), Ok(()));
    app.wait("the end of one", |t| (!t.rows.iter().any(|r| r.name == "my-app") && t.rows.iter().any(|r| r.name == "my-app-2")).then_some(()));
    assert!(matches!(now(link.end_session("my-app".into())), Err(ActError::Failed { .. })));
}
