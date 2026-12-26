//! One host: its connection, its session list, and everything the app does to a session without
//! a terminal. Every action opens a channel of its own on the one connection.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use client_core::detect::{self, AgentState};
use client_core::{HostSnapshot, KITTY, LISTING_SCRIPT, Seen, SessionInfo, SessionKey, Status, Tool, tmux};
use russh::ChannelMsg;
use serde_json::Value;
use tokio::sync::{Notify, mpsc, watch};
use tokio::time::{Instant, sleep, sleep_until, timeout, timeout_at};

use crate::chat::{Conversation, read_script};
use crate::connection::{CHECK_LIMIT, Connection, RUNTIME, exec, quote, reach};
use crate::message_box::{self, Sent};
use crate::elsewhere::{Elsewhere, Program, READ_CONFIG, programs};
use crate::places::{self, PLACES, Places};
use crate::{Asking, ChatItem, CloseReason, Dialog, GroupFiles, HostFile, Login, dialog, files, home};

const LIST_EVERY: Duration = Duration::from_secs(5);
const LIST_LIMIT: Duration = Duration::from_secs(20);
const ACT_LIMIT: Duration = Duration::from_secs(8);
const CHAT_LIMIT: Duration = Duration::from_secs(30);
/// For a large photo over a slow line
const PUT_LIMIT: Duration = Duration::from_secs(300);
/// The watcher says something every 10 s
const WATCHER_LIMIT: Duration = Duration::from_secs(30);
/// How often a chat is read where nothing tells that it has grown
const CHAT_EVERY: Duration = Duration::from_millis(1500);
/// With a watcher, in case a word from it was lost
const CHAT_AT_LEAST: Duration = Duration::from_secs(20);
const LONGEST_WAIT: Duration = Duration::from_secs(30);

/// The host's name inside this crate. client-core's session keys want one; the real one stays out
/// of commands and logs.
const HOST: &str = "host";
/// client-core's name for "this machine", which no host is here
const NOT_HERE: &str = "";
const SHELLS: [&str; 6] = ["bash", "zsh", "sh", "fish", "dash", "ksh"];

#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum HostState {
    Connecting,
    Online,
    /// Connected, but the host gives no list: what tmux or the host says
    NoList { detail: String },
    /// The next try comes by itself
    Offline { detail: String },
    /// Over until the user does something; the link is of no more use
    Stopped { reason: CloseReason },
}

#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum SessionState {
    /// It waits for the user
    Waiting,
    Error,
    /// It finished while nobody looked
    Done,
    Running,
    Idle,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SessionRow {
    pub name: String,
    pub state: SessionState,
    /// What it waits for, in the agent's own words
    pub reason: Option<String>,
    /// `claude`, `codex`, …; `None` for a shell
    pub agent: Option<String>,
    pub title: Option<String>,
    /// How full the agent's context is, in percent
    pub context: Option<u8>,
    /// Seconds since its last output
    pub quiet: Option<u64>,
    pub unread: bool,
    /// Claude's id of the conversation, for [`HostLink::chat`]
    pub chat: Option<String>,
    /// Claude's own pane, for the actions
    pub pane: Option<String>,
    /// The command that shows it, for a session tmux on this host does not have ([`crate::Target`])
    pub attach: Option<String>,
}

/// Called from a background thread, in order.
#[uniffi::export(with_foreign)]
pub trait HostListener: Send + Sync {
    fn log(&self, line: String);
    fn state(&self, state: HostState);
    fn sessions(&self, rows: Vec<SessionRow>);
    /// The reply Claude is writing in a session, as far as it is; empty when it writes none
    fn writing(&self, name: String, text: String);
}

#[derive(Debug, PartialEq, uniffi::Error)]
pub enum ActError {
    NotConnected,
    /// The connection failed on the way: whether it was done is not known
    Dropped,
    /// The host said no
    Failed { detail: String },
    /// Not started, with the reason for the user
    Refused { why: String },
    /// It waits for an answer: a message would answer it
    Asks,
    /// The agent has no message box on its screen
    NoMessageBox,
    /// There is nothing to send, or not to a session
    BadInput,
    /// The host has no such file
    NotThere,
    /// Nothing was typed: words that were not sent stand in its message box
    Draft { held: String },
    /// Not for a session that runs on another computer than the host
    Elsewhere,
}

impl std::fmt::Display for ActError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for ActError {}

/// What a Claude session shows right now
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Look {
    pub asking: Asking,
    pub working: bool,
}

#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum Answer {
    /// One of the dialog's numbers
    Choice { number: u32 },
    No,
}

#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum Answered {
    /// Sent, and the dialog is gone
    Done,
    /// Not sent: the screen shows something else now
    Changed,
    /// Sent, but the dialog still stands there
    Unconfirmed,
}

enum Order {
    List,
    Active(bool),
    Front(Option<String>),
    /// Another set of chats or replies is followed
    Chats,
}

/// A chat somebody waits for
struct Followed {
    grown: watch::Sender<u64>,
    wanted: Instant,
}

#[derive(Default)]
struct List {
    seen: Seen,
    /// As the host printed it
    listed: Option<HostSnapshot>,
    /// As the app sees it
    last: Option<HostSnapshot>,
    elsewhere: Vec<Elsewhere>,
    /// The session the user has in front of them
    front: Option<String>,
}

#[derive(Default)]
struct Shared {
    connection: Mutex<Option<Arc<Connection>>>,
    list: Mutex<List>,
    chats: Mutex<HashMap<String, Followed>>,
    /// See [`HostLink::read_along`]
    along: Mutex<Vec<String>>,
    /// Whether the host is asked again and again, as nothing there tells what changed
    asks: AtomicBool,
    /// The app is in the background
    asleep: AtomicBool,
    /// The sessions elsewhere are asked for now
    nudge: Notify,
}

impl Shared {
    /// The program that has the session, if it is not on the host itself
    fn program(&self, name: &str) -> Option<Program> {
        let list = self.list.lock().unwrap();
        list.elsewhere.iter().find(|one| one.shown && one.program.main == name).map(|one| one.program.clone())
    }

    fn program_of_chat(&self, id: &str) -> Option<Program> {
        self.list.lock().unwrap().elsewhere.iter().find(|one| one.has_chat(id)).map(|one| one.program.clone())
    }

    fn follow(&self, id: &str) -> watch::Receiver<u64> {
        let mut chats = self.chats.lock().unwrap();
        let now = Instant::now();
        let chat = chats.entry(id.to_string()).or_insert_with(|| Followed { grown: watch::Sender::new(0), wanted: now });
        chat.wanted = now;
        chat.grown.subscribe()
    }

    /// The chats the watcher shall look at. Who follows one asks again every CHAT_AT_LEAST.
    fn followed(&self) -> Vec<String> {
        let mut chats = self.chats.lock().unwrap();
        chats.retain(|_, chat| chat.wanted.elapsed() < CHAT_AT_LEAST * 2);
        let mut ids: Vec<String> = chats.keys().cloned().collect();
        ids.sort();
        ids
    }

    /// The sessions that write a reply now which somebody reads, with their panes
    fn writers(&self) -> Vec<(String, String)> {
        let along = self.along.lock().unwrap().clone();
        let list = self.list.lock().unwrap();
        let sessions = list.last.iter().flat_map(|snapshot| &snapshot.sessions);
        let elsewhere = |name: &str| list.elsewhere.iter().any(|one| one.shown && one.program.main == name);
        sessions
            // The host's watcher has no screen of theirs
            .filter(|s| !elsewhere(&s.key.name))
            .filter(|s| s.key.host == HOST && s.tool == Tool::Claude && s.status == Status::Running && along.contains(&s.key.name))
            .filter_map(|s| Some((s.key.name.clone(), s.pane.clone()?)))
            .collect()
    }

    /// Whoever follows `id`, or any chat, reads it now
    fn grown(&self, id: Option<&str>) {
        for (known, chat) in self.chats.lock().unwrap().iter() {
            if id.is_none_or(|id| id == known) {
                chat.grown.send_modify(|n| *n += 1);
            }
        }
    }

    /// Takes a list as the host printed it, and tells the app
    fn listed(&self, text: &str, shown: &mut Option<HostState>, listener: &Arc<dyn HostListener>) {
        let snapshot = client_core::parse_listing(HOST, text);
        let state = if snapshot.online {
            HostState::Online
        } else {
            HostState::NoList { detail: snapshot.error.clone().unwrap_or_default() }
        };
        if snapshot.online {
            self.list.lock().unwrap().listed = Some(snapshot);
            self.publish(listener);
        }
        if shown.as_ref() != Some(&state) {
            listener.log(if state == HostState::Online { "listed".into() } else { "no list from the host".into() });
            listener.state(state.clone());
            *shown = Some(state);
        }
    }

    /// Lists now, here and elsewhere
    fn ask(&self, orders: &mpsc::UnboundedSender<Order>) {
        let _ = orders.send(Order::List);
        self.nudge.notify_one();
    }

    fn connection(&self) -> Result<Arc<Connection>, ActError> {
        self.connection.lock().unwrap().clone().ok_or(ActError::NotConnected)
    }

    fn publish(&self, listener: &Arc<dyn HostListener>) {
        let mut list = self.list.lock().unwrap();
        let List { seen, listed, last, front, elsewhere } = &mut *list;
        let Some(listed) = listed else { return };
        let snapshot = last.insert(listed.clone());
        for one in elsewhere.iter_mut() {
            one.put_into(snapshot);
        }
        seen.apply(snapshot);
        if let Some(name) = front {
            let key = key(name);
            seen.opened(&key);
            seen.looked(&key);
            seen.apply(snapshot);
        }
        seen.forget_missing(snapshot);
        // Claude outside tmux has nothing to attach to or to type into
        let rows = snapshot.sessions.iter().filter(|s| s.key.host != KITTY).map(|s| {
            let program = elsewhere.iter().find(|one| one.shown && one.program.main == s.key.name);
            SessionRow { attach: program.map(|one| one.program.attach()), ..row(s, seen) }
        }).collect();
        drop(list);
        listener.sessions(rows);
    }
}

fn key(name: &str) -> SessionKey {
    SessionKey { host: HOST.into(), name: name.into() }
}

fn row(session: &SessionInfo, seen: &Seen) -> SessionRow {
    SessionRow {
        name: session.key.name.clone(),
        state: match session.status {
            Status::Waiting => SessionState::Waiting,
            Status::Error => SessionState::Error,
            Status::Unseen => SessionState::Done,
            Status::Running => SessionState::Running,
            Status::Idle => SessionState::Idle,
        },
        reason: session.reason.clone(),
        agent: session.tool.agent_id().map(str::to_string),
        title: session.title.clone(),
        context: session.context_pct,
        quiet: session.last_output_age_s,
        unread: seen.unread(&session.key),
        chat: session.session_id.clone(),
        pane: session.pane.clone(),
        attach: None,
    }
}

/// client-core's builders give a whole ssh command line; its last word is what the host runs.
fn on_host(mut argv: Vec<String>) -> String {
    argv.pop().unwrap_or_default()
}

/// `script` read by sh, whatever the user's own shell is
pub(crate) fn sh(script: &str) -> String {
    format!("sh -c {}", quote(script))
}

/// `script` where the session is
fn there(program: &Option<Program>, script: &str) -> String {
    program.as_ref().map_or_else(|| sh(script), |program| program.script(script))
}

/// Runs on the network threads, and to its end even when the caller stops waiting
async fn finish<T: Send + 'static>(work: impl Future<Output = Result<T, ActError>> + Send + 'static) -> Result<T, ActError> {
    RUNTIME.spawn(work).await.unwrap_or(Err(ActError::Dropped))
}

async fn run(connection: &Connection, command: &str, input: Vec<u8>, limit: Duration) -> Result<String, ActError> {
    Ok(String::from_utf8_lossy(&run_bytes(connection, command, input, limit).await?).into_owned())
}

async fn run_bytes(connection: &Connection, command: &str, input: Vec<u8>, limit: Duration) -> Result<Vec<u8>, ActError> {
    let ran = exec(connection, command, input, limit).await.map_err(|_| ActError::Dropped)?;
    match ran.status {
        Some(0) => Ok(ran.out),
        status => Err(ActError::Failed { detail: format!("status {}", status.map_or("none".into(), |s| s.to_string())) }),
    }
}

/// A pane as it is now
struct Pane {
    command: String,
    title: String,
    screen: String,
}

impl Pane {
    async fn read(connection: &Connection, program: &Option<Program>, target: &str) -> Result<Pane, ActError> {
        let t = quote(target);
        let script = format!(
            "tmux -u display-message -p -t {t} '#{{pane_current_command}}' && tmux -u display-message -p -t {t} '#{{pane_title}}' && tmux -u capture-pane -p -t {t}"
        );
        let out = run(connection, &there(program, &script), Vec::new(), ACT_LIMIT).await?;
        let mut parts = out.splitn(3, '\n').map(str::to_string);
        let mut next = || parts.next().unwrap_or_default();
        Ok(Pane { command: next(), title: next(), screen: next() })
    }

    /// `None` when the screen shows something other than the conversation
    fn state(&self) -> Option<AgentState> {
        let lines: Vec<&str> = self.screen.lines().collect();
        detect::detect("claude", &lines, &self.title).map(|found| found.state).filter(|s| *s != AgentState::Unknown)
    }

    fn look(&self) -> Look {
        let state = self.state();
        let asking = match dialog::permission(&self.screen) {
            Some(dialog) => Asking::Permission { dialog },
            None if state == Some(AgentState::Blocked) => Asking::Unclear,
            None => Asking::Nothing,
        };
        Look { asking, working: state == Some(AgentState::Working) }
    }

    /// Whether what is typed goes into Claude's message box: `❯` right under its upper edge
    fn takes_messages(&self) -> Result<(), ActError> {
        if SHELLS.contains(&self.command.trim_start_matches('-')) {
            return Err(ActError::NoMessageBox);
        }
        match self.state() {
            _ if dialog::permission(&self.screen).is_some() => return Err(ActError::Asks),
            Some(AgentState::Blocked) => return Err(ActError::Asks),
            None => return Err(ActError::NoMessageBox),
            _ => {}
        }
        let lines: Vec<&str> = self.screen.lines().collect();
        let open = lines.windows(2).any(|pair| pair[0].starts_with("──") && pair[1].starts_with('❯'));
        if open { Ok(()) } else { Err(ActError::NoMessageBox) }
    }
}

async fn still_up(connection: &Connection, program: &Option<Program>, target: &str, seen: &Dialog) -> Result<bool, ActError> {
    Ok(dialog::permission(&Pane::read(connection, program, target).await?.screen).as_ref() == Some(seen))
}

/// `text` as a message: no control characters but line ends and tabs. An escape sequence in it
/// could end the paste early, and the rest would be keys.
fn clean(text: &str) -> Option<String> {
    let text: String =
        text.replace("\r\n", "\n").chars().filter(|c| !c.is_control() || matches!(c, '\n' | '\t')).collect();
    let text = text.trim();
    (!text.is_empty()).then(|| text.to_string())
}

/// The connection to one host. It connects, lists every few seconds and connects again by itself
/// until [`HostState::Stopped`] or [`HostLink::close`].
#[derive(uniffi::Object)]
pub struct HostLink {
    orders: mpsc::UnboundedSender<Order>,
    cancel: Arc<Notify>,
    shared: Arc<Shared>,
}

#[uniffi::export]
impl HostLink {
    #[uniffi::constructor]
    pub fn start(login: Login, listener: Arc<dyn HostListener>) -> Arc<Self> {
        let (orders, receiver) = mpsc::unbounded_channel();
        let cancel = Arc::new(Notify::new());
        let shared = Arc::new(Shared::default());
        let link = Arc::new(Self { orders, cancel: cancel.clone(), shared: shared.clone() });
        RUNTIME.spawn(async move {
            tokio::select! {
                _ = keep(login, receiver, &shared, &listener) => {}
                _ = cancel.notified() => {}
            }
            shared.connection.lock().unwrap().take();
        });
        link
    }

    /// Lists now, or connects now
    pub fn refresh(&self) {
        self.shared.ask(&self.orders);
    }

    /// False while the app is in the background: no list, no new connection
    pub fn set_active(&self, active: bool) {
        self.shared.asleep.store(!active, Ordering::Relaxed);
        let _ = self.orders.send(Order::Active(active));
        self.shared.nudge.notify_one();
    }

    /// The session the user is looking at: it never counts as unread or as done unseen
    pub fn set_front(&self, name: Option<String>) {
        let _ = self.orders.send(Order::Front(name));
    }

    /// The sessions whose replies are shown while Claude writes them
    pub fn read_along(&self, names: Vec<String>) {
        *self.shared.along.lock().unwrap() = names;
        let _ = self.orders.send(Order::Chats);
    }

    pub fn close(&self) {
        self.cancel.notify_one();
    }

    /// What a Claude session shows right now
    pub async fn look(&self, name: String, pane: Option<String>) -> Result<Look, ActError> {
        let connection = self.shared.connection()?;
        let program = self.shared.program(&name);
        finish(async move { Ok(Pane::read(&connection, &program, &tmux::pane_target(&key(&name), pane.as_deref())).await?.look()) })
            .await
    }

    /// Answers the dialog the user saw, only if a fresh look still shows the very same one.
    pub async fn answer(&self, name: String, pane: Option<String>, seen: Dialog, answer: Answer) -> Result<Answered, ActError> {
        let keys = match answer {
            Answer::Choice { number } if seen.choices.iter().any(|c| c.number == number && number < 10) => number.to_string(),
            Answer::Choice { .. } => return Err(ActError::BadInput),
            Answer::No => client_core::approve::NO_KEY.to_string(),
        };
        let connection = self.shared.connection()?;
        let program = self.shared.program(&name);
        let (orders, shared) = (self.orders.clone(), self.shared.clone());
        finish(async move {
            let key = key(&name);
            let target = tmux::pane_target(&key, pane.as_deref());
            if !still_up(&connection, &program, &target, &seen).await? {
                shared.ask(&orders);
                return Ok(Answered::Changed);
            }
            let press = on_host(tmux::send_keys_argv(&key, pane.as_deref(), &keys, NOT_HERE));
            run(&connection, &there(&program, &press), Vec::new(), ACT_LIMIT).await?;
            let mut answered = Answered::Unconfirmed;
            for _ in 0..10 {
                sleep(Duration::from_millis(200)).await;
                if !still_up(&connection, &program, &target, &seen).await? {
                    answered = Answered::Done;
                    break;
                }
            }
            shared.ask(&orders);
            Ok(answered)
        })
        .await
    }

    /// Types a message into Claude's message box and sends it. Not while it asks something, and not
    /// after words that stand there already.
    pub async fn send(&self, name: String, pane: Option<String>, text: String) -> Result<(), ActError> {
        let text = clean(&text).ok_or(ActError::BadInput)?;
        let connection = self.shared.connection()?;
        let program = self.shared.program(&name);
        let (orders, shared) = (self.orders.clone(), self.shared.clone());
        let short: String = text.chars().take(60).collect();
        finish(async move {
            let target = tmux::pane_target(&key(&name), pane.as_deref());
            Pane::read(&connection, &program, &target).await?.takes_messages()?;
            let script = message_box::script(&target, &tmux::buffer_name());
            match message_box::said(&run(&connection, &there(&program, &script), text.into_bytes(), ACT_LIMIT).await?) {
                Sent::Yes => {}
                Sent::Held(held) => return Err(ActError::Draft { held }),
                // A question may have come up since the look
                Sent::NoBox => {
                    Pane::read(&connection, &program, &target).await?.takes_messages()?;
                    return Err(ActError::NoMessageBox);
                }
                Sent::Unsent => {
                    shared.ask(&orders);
                    return Err(ActError::Draft { held: short });
                }
            }
            shared.ask(&orders);
            Ok(())
        })
        .await
    }

    /// Stops Claude's turn. True when it was sent: only while Claude works, because the same key
    /// means No to a dialog.
    pub async fn interrupt(&self, name: String, pane: Option<String>) -> Result<bool, ActError> {
        let connection = self.shared.connection()?;
        let program = self.shared.program(&name);
        let (orders, shared) = (self.orders.clone(), self.shared.clone());
        finish(async move {
            let key = key(&name);
            let look = Pane::read(&connection, &program, &tmux::pane_target(&key, pane.as_deref())).await?.look();
            if !look.working || look.asking != Asking::Nothing {
                return Ok(false);
            }
            let press = on_host(tmux::send_keys_argv(&key, pane.as_deref(), "Escape", NOT_HERE));
            run(&connection, &there(&program, &press), Vec::new(), ACT_LIMIT).await?;
            shared.ask(&orders);
            Ok(true)
        })
        .await
    }

    /// What the computer calls itself, without its domain
    pub async fn host_name(&self) -> Result<String, ActError> {
        let connection = self.shared.connection()?;
        finish(async move { Ok(run(&connection, "uname -n", Vec::new(), ACT_LIMIT).await?.trim().split('.').next().unwrap_or_default().to_string()) })
            .await
    }

    /// Reads the four files about a group of sessions in `folder` on the host; `~/` in front is the home folder.
    pub async fn group_files(&self, folder: String) -> Result<GroupFiles, ActError> {
        let script = home::read_script(&folder).ok_or(ActError::BadInput)?;
        let connection = self.shared.connection()?;
        finish(async move { Ok(home::parse(&run(&connection, &sh(&script), Vec::new(), CHAT_LIMIT).await?)) }).await
    }

    /// Those of `paths` ([`Chat::paths`]) that are files now, newest first.
    pub async fn session_files(&self, name: String, pane: Option<String>, paths: Vec<String>) -> Result<Vec<HostFile>, ActError> {
        let connection = self.shared.connection()?;
        if self.shared.program(&name).is_some() {
            // The same path here would be another file
            return Err(ActError::Elsewhere);
        }
        finish(async move {
            let script = files::session_script(&tmux::pane_target(&key(&name), pane.as_deref()));
            let paths = paths.iter().filter(|p| !p.contains(['\n', '\0'])).map(|p| format!("{p}\n")).collect::<String>();
            Ok(files::listed(&run(&connection, &sh(&script), paths.into_bytes(), CHAT_LIMIT).await?))
        })
        .await
    }

    /// What a path is that a session named. A relative one starts where the session is.
    pub async fn find_file(&self, name: String, path: String) -> Result<HostFile, ActError> {
        let connection = self.shared.connection()?;
        if self.shared.program(&name).is_some() {
            return Err(ActError::Elsewhere);
        }
        finish(async move {
            let find = on_host(client_core::files::locate_argv(&key(&name), &path, NOT_HERE));
            let out = run(&connection, &find, Vec::new(), ACT_LIMIT).await.map_err(|why| match why {
                ActError::Failed { .. } => ActError::NotThere,
                why => why,
            })?;
            client_core::files::parse_located(&out).and_then(files::located).ok_or(ActError::NotThere)
        })
        .await
    }

    /// The folders and agents to choose from for a new session.
    pub async fn places(&self) -> Result<Places, ActError> {
        let connection = self.shared.connection()?;
        finish(async move { Ok(places::places(&run(&connection, &sh(PLACES), Vec::new(), CHAT_LIMIT).await?)) }).await
    }

    /// The names of the folders in `folder`; `~/` in front is the home folder.
    pub async fn folders_in(&self, folder: String) -> Result<Vec<String>, ActError> {
        let script = places::inside_script(&folder).ok_or(ActError::BadInput)?;
        let connection = self.shared.connection()?;
        finish(async move { Ok(places::inside(&run(&connection, &sh(&script), Vec::new(), ACT_LIMIT).await?)) }).await
    }

    /// Starts a session in `folder` and types `command` into its shell, as tmls does; none is only
    /// the shell. Without a name it gets the one of the repository or folder. Returns the name.
    pub async fn start_session(&self, folder: String, name: Option<String>, command: Vec<String>) -> Result<String, ActError> {
        let refused = |why: String| ActError::Refused { why };
        if !places::is_folder(&folder) || command.iter().any(|word| word.chars().any(char::is_control)) {
            return Err(ActError::BadInput);
        }
        let given = name.map(|name| name.trim().to_string()).filter(|name| !name.is_empty());
        if let Some(name) = &given {
            tmux::valid_session_name(name).map_err(refused)?;
        }
        let connection = self.shared.connection()?;
        let (orders, shared) = (self.orders.clone(), self.shared.clone());
        finish(async move {
            let first = match &given {
                Some(name) => name.clone(),
                None => {
                    let ask = on_host(tmux::derived_name_argv(HOST, &folder, NOT_HERE));
                    places::usable(&run(&connection, &sh(&ask), Vec::new(), ACT_LIMIT).await?)
                }
            };
            let mut name = first.clone();
            for number in 2.. {
                // A session elsewhere has the name in the list too
                let taken = shared.program(&name).is_some();
                let (status, said) = if taken { (Some(3), String::new()) } else {
                    let new = tmux::NewSession {
                        host: HOST.into(), folder: folder.clone(), name: name.clone(),
                        start: tmux::Start::Preset(command.clone()), size: Some((120, 40)),
                    };
                    let ran = exec(&connection, &sh(&on_host(tmux::new_session_argv(&new, NOT_HERE))), Vec::new(), ACT_LIMIT)
                        .await.map_err(|_| ActError::Dropped)?;
                    (ran.status, String::from_utf8_lossy(&ran.out).trim().to_string())
                };
                let taken = taken || (status == Some(3) && said.ends_with("already exists"));
                match status {
                    Some(0) => break,
                    _ if taken && given.is_none() && number < 100 => name = format!("{first}-{number}"),
                    _ if taken => return Err(refused(format!("a session named {name} already exists"))),
                    Some(3) => return Err(refused(said)),
                    status => return Err(ActError::Failed { detail: format!("status {status:?}") }),
                }
            }
            shared.ask(&orders);
            Ok(name)
        })
        .await
    }

    /// Ends the session and everything that runs in it. Not one that runs elsewhere.
    pub async fn end_session(&self, name: String) -> Result<(), ActError> {
        if self.shared.program(&name).is_some() {
            return Err(ActError::Elsewhere);
        }
        let connection = self.shared.connection()?;
        let (orders, shared) = (self.orders.clone(), self.shared.clone());
        finish(async move {
            run(&connection, &on_host(tmux::kill_argv(&key(&name), NOT_HERE)), Vec::new(), ACT_LIMIT).await?;
            shared.ask(&orders);
            Ok(())
        })
        .await
    }

    /// Puts a file of this device where the session can read it. Returns its path there.
    pub async fn put_file(&self, session: String, name: String, data: Vec<u8>) -> Result<String, ActError> {
        if data.is_empty() || data.len() > files::MOST_BYTES {
            return Err(ActError::BadInput);
        }
        let connection = self.shared.connection()?;
        let program = self.shared.program(&session);
        let since = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs());
        let name = files::own_name(&name, &format!("{since}-{:08x}", rand::random::<u32>()));
        let command = program.map_or_else(|| sh(&files::put_script(&name, data.len())), |program| program.put(&name));
        finish(async move {
            let said = run(&connection, &command, data, PUT_LIMIT).await?;
            let path = said.lines().last().unwrap_or("");
            if path.starts_with('/') { Ok(path.into()) } else { Err(ActError::Failed { detail: "no path".into() }) }
        })
        .await
    }

    /// `length` bytes of a file from byte `start`, fewer at its end
    pub async fn read_file(&self, path: String, start: u64, length: u32) -> Result<Vec<u8>, ActError> {
        let connection = self.shared.connection()?;
        finish(async move { run_bytes(&connection, &sh(&files::part_script(&path, start, length)), Vec::new(), CHAT_LIMIT).await })
            .await
    }

    /// The conversation with this id ([`SessionRow::chat`]). Reads nothing yet.
    pub fn chat(&self, id: String) -> Arc<Chat> {
        let grown = tokio::sync::Mutex::new(self.shared.follow(&id));
        let orders = self.orders.clone();
        Arc::new(Chat { id, shared: self.shared.clone(), conversation: Arc::default(), grown: Arc::new(grown), orders, reading: Arc::default() })
    }
}

/// One Claude conversation, read bit by bit. It survives a dropped connection.
#[derive(uniffi::Object)]
pub struct Chat {
    id: String,
    shared: Arc<Shared>,
    conversation: Arc<tokio::sync::Mutex<Conversation>>,
    grown: Arc<tokio::sync::Mutex<watch::Receiver<u64>>>,
    orders: mpsc::UnboundedSender<Order>,
    /// For a session elsewhere: the reading that goes on
    reading: Arc<tokio::sync::Mutex<Option<Reading>>>,
}

#[derive(Clone, Copy, PartialEq)]
enum Read {
    Starts,
    /// What was there at the start is read
    Loaded,
    Ended { well: bool },
}

struct Reading {
    state: watch::Receiver<Read>,
    /// It ends with this
    _stop: tokio::sync::oneshot::Sender<()>,
}

impl Reading {
    fn start(
        connection: Arc<Connection>, command: String, id: String, shared: Arc<Shared>,
        conversation: Arc<tokio::sync::Mutex<Conversation>>,
    ) -> Self {
        let (stop, stopped) = tokio::sync::oneshot::channel();
        let (tell, state) = watch::channel(Read::Starts);
        RUNTIME.spawn(async move {
            let well = read_on(&connection, &command, &id, &shared, &conversation, &tell, stopped).await;
            tell.send_replace(Read::Ended { well });
            shared.grown(Some(&id));
        });
        Self { state, _stop: stop }
    }
}

/// Takes lines from [`Program::record`] until nobody wants them. False when it could not.
async fn read_on(
    connection: &Arc<Connection>, command: &str, id: &str, shared: &Shared,
    conversation: &tokio::sync::Mutex<Conversation>, tell: &watch::Sender<Read>, mut stopped: tokio::sync::oneshot::Receiver<()>,
) -> bool {
    let Ok(channel) = connection.channel_open_session().await else { return false };
    if channel.exec(true, command).await.is_err() {
        return false;
    }
    let (mut output, input) = channel.split();
    let mut buffer = Vec::new();
    // Until all is there the chat keeps what it had
    let mut loading = Some(Conversation::default());
    let (mut begun, mut well) = (false, false);
    let mut look = tokio::time::interval(Duration::from_secs(1));
    loop {
        tokio::select! {
            message = output.wait() => match message {
                Some(ChannelMsg::Data { data }) => {
                    buffer.extend_from_slice(&data);
                    let mut new = false;
                    let mut from = 0;
                    while let Some(end) = buffer[from..].iter().position(|b| *b == b'\n').map(|at| from + at) {
                        let line = String::from_utf8_lossy(&buffer[from..end]);
                        if !std::mem::replace(&mut begun, true) {
                            // `none`: nothing is written yet
                            well = true;
                        } else if line == "loaded" && let Some(mut all) = loading.take() {
                            all.news = true;
                            *conversation.lock().await = all;
                            tell.send_replace(Read::Loaded);
                        } else if let Some(all) = &mut loading {
                            all.hear(&line);
                        } else {
                            conversation.lock().await.hear(&line);
                            new = true;
                        }
                        from = end + 1;
                    }
                    buffer.drain(..from);
                    if new {
                        shared.grown(Some(id));
                    }
                }
                Some(ChannelMsg::Close) | None => break,
                Some(_) => {}
            },
            _ = &mut stopped => break,
            _ = look.tick() => {
                let linked = shared.connection().is_ok_and(|now| Arc::ptr_eq(&now, connection));
                if !linked || !shared.followed().iter().any(|one| one == id) {
                    break;
                }
            }
        }
    }
    // Its end: it stops when its input does
    let _ = timeout(CHECK_LIMIT, async {
        let _ = input.eof().await;
        let _ = input.close().await;
    })
    .await;
    well
}

#[uniffi::export]
impl Chat {
    /// Reads what is new. The whole conversation when something changed, else `None`.
    pub async fn refresh(&self) -> Result<Option<Vec<ChatItem>>, ActError> {
        // What grows from here on is news again
        self.grown.lock().await.mark_unchanged();
        let connection = self.shared.connection()?;
        let (id, conversation) = (self.id.clone(), self.conversation.clone());
        if let Some(program) = self.shared.program_of_chat(&id) {
            let command = program.record(&id).ok_or(ActError::BadInput)?;
            let (reading, shared) = (self.reading.clone(), self.shared.clone());
            return finish(async move {
                let mut reading = reading.lock().await;
                shared.follow(&id);
                if reading.as_ref().is_none_or(|one| matches!(*one.state.borrow(), Read::Ended { .. })) {
                    *reading = Some(Reading::start(connection, command, id, shared, conversation.clone()));
                }
                let mut state = reading.as_ref().map(|one| one.state.clone()).ok_or(ActError::Dropped)?;
                let now = timeout(CHAT_LIMIT, state.wait_for(|now| *now != Read::Starts)).await;
                match now.map(|now| now.map(|now| *now)) {
                    Ok(Ok(Read::Loaded | Read::Ended { well: true })) => {
                        let mut conversation = conversation.lock().await;
                        Ok(std::mem::take(&mut conversation.news).then(|| conversation.items()))
                    }
                    _ => {
                        *reading = None;
                        Err(ActError::Dropped)
                    }
                }
            })
            .await;
        }
        finish(async move {
            let mut conversation = conversation.lock().await;
            let script = read_script(&id, conversation.next).ok_or(ActError::BadInput)?;
            let out = run(&connection, &sh(&script), Vec::new(), CHAT_LIMIT).await?;
            Ok(conversation.take(&out).then(|| conversation.items()))
        })
        .await
    }

    /// The files it changed or named in its replies, as written there, newest first
    pub async fn paths(&self) -> Vec<String> {
        self.conversation.lock().await.paths()
    }

    /// Waits until it is worth to call [`Chat::refresh`] again
    pub async fn changed(&self) {
        let (id, shared, grown, orders) = (self.id.clone(), self.shared.clone(), self.grown.clone(), self.orders.clone());
        let _ = finish(async move {
            // Its own copy: the next reading must not wait for this one's end
            let mut news = {
                let mut grown = grown.lock().await;
                let fresh = shared.follow(&id);
                if grown.has_changed().is_err() {
                    // Nobody followed it for a while
                    *grown = fresh;
                }
                grown.clone()
            };
            let _ = orders.send(Order::Chats);
            let limit = if shared.asks.load(Ordering::Relaxed) { CHAT_EVERY } else { CHAT_AT_LEAST };
            let _ = timeout(limit, news.changed()).await;
            Ok(())
        })
        .await;
    }
}

/// Connects and lists until nobody wants the link any more, or only the user can help.
async fn keep(
    login: Login,
    mut orders: mpsc::UnboundedReceiver<Order>,
    shared: &Arc<Shared>,
    listener: &Arc<dyn HostListener>,
) {
    let mut active = true;
    let mut failures = 0;
    loop {
        while !active {
            match orders.recv().await {
                Some(order) => note(order, &mut active, shared),
                None => return,
            }
        }
        listener.state(HostState::Connecting);
        let log = |line: &str| listener.log(line.to_string());
        let reason = match reach(login.clone(), &log).await {
            Ok(connection) => {
                failures = 0;
                let connection = Arc::new(connection);
                *shared.connection.lock().unwrap() = Some(connection.clone());
                let ended = tokio::select! {
                    ended = list(&connection, &mut orders, &mut active, shared, listener) => ended,
                    never = list_elsewhere(&connection, shared, listener) => match never {},
                };
                shared.connection.lock().unwrap().take();
                match ended {
                    Some(detail) => CloseReason::Lost { detail },
                    None => return,
                }
            }
            Err(reason) => reason,
        };
        let detail = match reason {
            CloseReason::Unreachable { detail } | CloseReason::Lost { detail } => detail,
            reason => {
                listener.state(HostState::Stopped { reason });
                return;
            }
        };
        listener.log(format!("no connection: {detail}"));
        listener.state(HostState::Offline { detail });
        let wait = Duration::from_secs(1 << failures.min(5)).min(LONGEST_WAIT);
        failures += 1;
        let until = Instant::now() + wait;
        // Any wish to list, and the return to the app, try again at once
        while let Ok(order) = timeout_at(until, orders.recv()).await {
            let Some(order) = order else { return };
            let now = matches!(order, Order::List | Order::Active(true));
            note(order, &mut active, shared);
            if now {
                break;
            }
        }
    }
}

/// Asks the programs of the host's file for their sessions, every few seconds while the app is active
async fn list_elsewhere(connection: &Connection, shared: &Shared, listener: &Arc<dyn HostListener>) -> std::convert::Infallible {
    let found = run(connection, &sh(READ_CONFIG), Vec::new(), ACT_LIMIT).await.map(|text| programs(&text)).unwrap_or_default();
    {
        let mut list = shared.list.lock().unwrap();
        // What was known before the connection was lost stays
        let mut known = std::mem::take(&mut list.elsewhere);
        list.elsewhere = found.iter().map(|program| {
            match known.iter().position(|one| one.program == *program) {
                Some(at) => known.swap_remove(at),
                None => Elsewhere::new(program.clone()),
            }
        }).collect();
    }
    if found.is_empty() {
        return std::future::pending().await;
    }
    listener.log("a program on the host has sessions too".into());
    loop {
        if !shared.asleep.load(Ordering::Relaxed) {
            for (at, program) in found.iter().enumerate() {
                let text = run(connection, &program.list(), Vec::new(), ACT_LIMIT).await.ok();
                let said = text.map(|text| client_core::parse_listing(HOST, &text));
                if let Some(one) = shared.list.lock().unwrap().elsewhere.get_mut(at) {
                    one.heard(said);
                }
                shared.publish(listener);
            }
        }
        let _ = timeout(LIST_EVERY, shared.nudge.notified()).await;
    }
}

/// An order while there is no connection
fn note(order: Order, active: &mut bool, shared: &Shared) {
    match order {
        Order::List | Order::Chats => {}
        Order::Active(now) => *active = now,
        Order::Front(name) => shared.list.lock().unwrap().front = name,
    }
}

/// The watcher on the host, and how it ended
enum Watched {
    /// The app went to the background, or came back
    Paused,
    /// The connection is gone, or the app let go of the link
    Over(Option<String>),
    /// It does not run there, or no longer
    Failed,
}

/// Runs `watch.py` on the host and passes on what it says, while the app is active.
async fn watch_host(
    connection: &Connection,
    orders: &mut mpsc::UnboundedReceiver<Order>,
    active: &mut bool,
    shown: &mut Option<HostState>,
    shared: &Shared,
    listener: &Arc<dyn HostListener>,
) -> Watched {
    let Ok(channel) = connection.channel_open_session().await else { return Watched::Failed };
    if channel.exec(true, watch_command()).await.is_err() {
        return Watched::Failed;
    }
    let (mut output, stdin) = channel.split();
    let (mut buffer, mut text) = (Vec::new(), String::new());
    let (mut chats, mut writers) = (Vec::new(), Vec::new());
    let mut heard = Instant::now();
    let mut watching = false;
    // What the app was told last. The dot of a running tool blinks, which changes the last block
    let mut told: HashMap<String, String> = HashMap::new();
    let mut tell = |name: &str, text: String| {
        if told.get(name).map_or("", String::as_str) != text {
            told.insert(name.to_string(), text.clone());
            listener.writing(name.to_string(), text);
        }
    };
    let result = loop {
        let now = (shared.followed(), shared.writers());
        if now != (chats.clone(), writers.clone()) {
            for (name, _) in writers.iter().filter(|writer| !now.1.contains(writer)) {
                tell(name, String::new());
            }
            (chats, writers) = now;
            let screens: Vec<&String> = writers.iter().map(|(_, pane)| pane).collect();
            let order = serde_json::json!({ "chats": chats, "screens": screens }).to_string() + "\n";
            if stdin.data_bytes(order.into_bytes()).await.is_err() {
                break Watched::Failed;
            }
        }
        tokio::select! {
            message = output.wait() => match message {
                Some(ChannelMsg::Data { data }) => {
                    heard = Instant::now();
                    buffer.extend_from_slice(&data);
                    while let Some(end) = buffer.iter().position(|b| *b == b'\n') {
                        let line: Vec<u8> = buffer.drain(..=end).collect();
                        let Ok(said) = serde_json::from_slice::<Value>(&line) else { continue };
                        if let Some(list) = said["list"].as_str() {
                            text = list.to_string();
                        } else if let (Some(clock), Some((_, rest))) = (said["beat"].as_u64(), text.split_once('\n')) {
                            text = format!("{clock}\n{rest}");
                        } else if let (Some(pane), Some(block)) = (said["screen"].as_str(), said["text"].as_str()) {
                            for (name, _) in writers.iter().filter(|(_, p)| p == pane) {
                                tell(name, crate::writing::reply(block));
                            }
                            continue;
                        } else if let Some(program) = said["slow"].as_str() {
                            listener.log(format!("the host is slow: {program}"));
                            continue;
                        } else {
                            shared.grown(said["chat"].as_str());
                            continue;
                        }
                        if !std::mem::replace(&mut watching, true) {
                            listener.log("watching".into());
                            // Whoever missed something while nobody watched
                            shared.grown(None);
                        }
                        shared.listed(&text, shown, listener);
                    }
                }
                Some(ChannelMsg::Close) | None => break Watched::Failed,
                Some(_) => {}
            },
            () = sleep_until(heard + WATCHER_LIMIT) => break Watched::Failed,
            order = orders.recv() => match order {
                None => break Watched::Over(None),
                Some(Order::Chats) => {}
                Some(Order::List) => {
                    let _ = stdin.data_bytes(b"{\"now\": 1}\n".to_vec()).await;
                }
                Some(Order::Active(now)) => {
                    // Also when the app was only away for a moment and nobody said that it left:
                    // a dead connection can look alive
                    *active = now;
                    break Watched::Paused;
                }
                Some(Order::Front(name)) => {
                    shared.list.lock().unwrap().front = name;
                    shared.publish(listener);
                }
            },
        }
    };
    for (name, _) in &writers {
        tell(name, String::new());
    }
    // Its end: it stops when its input does
    let _ = timeout(CHECK_LIMIT, async {
        let _ = stdin.eof().await;
        let _ = stdin.close().await;
    })
    .await;
    if matches!(result, Watched::Failed) && !answers(connection).await {
        return Watched::Over(Some("connection dropped".into()));
    }
    result
}

/// While it lives the chats are asked for every CHAT_EVERY
struct Asks<'a>(&'a Shared);

impl<'a> Asks<'a> {
    fn start(shared: &'a Shared) -> Self {
        shared.asks.store(true, Ordering::Relaxed);
        shared.grown(None);
        Self(shared)
    }
}

impl Drop for Asks<'_> {
    fn drop(&mut self) {
        self.0.asks.store(false, Ordering::Relaxed);
    }
}

async fn answers(connection: &Connection) -> bool {
    matches!(timeout(CHECK_LIMIT, connection.send_ping()).await, Ok(Ok(())))
}

/// On a Mac without the developer tools `python3` is only a question on its screen whether to
/// install them: there it counts as missing.
fn watch_command() -> String {
    const AGENTS: &str = "\n  e='";
    let agents = LISTING_SCRIPT.split_once(AGENTS).and_then(|(_, rest)| rest.split_once('\'')).map_or("", |(names, _)| names);
    sh(&format!(
        "[ \"$(uname)\" != Darwin ] || xcode-select -p >/dev/null 2>&1 || exit 127; exec python3 -c {} {}",
        quote(include_str!("watch.py")),
        quote(agents)
    ))
}

/// Lists while the connection holds. Why it ended, or `None` when the app let go of the link.
async fn list(
    connection: &Connection,
    orders: &mut mpsc::UnboundedReceiver<Order>,
    active: &mut bool,
    shared: &Shared,
    listener: &Arc<dyn HostListener>,
) -> Option<String> {
    let mut shown = None;
    let mut failures = 0;
    // One that ran for a while may fail once more; where it cannot run the host is asked instead
    while failures < 2 {
        if *active {
            let start = Instant::now();
            match watch_host(connection, orders, active, &mut shown, shared, listener).await {
                Watched::Over(detail) => return detail,
                Watched::Failed if start.elapsed() < WATCHER_LIMIT => failures = 2,
                Watched::Failed => failures += 1,
                Watched::Paused => {}
            }
        }
        while !*active {
            note(orders.recv().await?, active, shared);
        }
        if failures == 0 && !answers(connection).await {
            return Some("no answer after a pause".into());
        }
    }
    listener.log("no watcher on the host, asking it instead".into());
    let _asks = Asks::start(shared);
    let mut due = Instant::now();
    loop {
        if *active && Instant::now() >= due {
            let ran = match exec(connection, "sh -s", LISTING_SCRIPT.into(), LIST_LIMIT).await {
                Ok(ran) => ran,
                Err(detail) => return Some(detail),
            };
            shared.listed(&String::from_utf8_lossy(&ran.out), &mut shown, listener);
            due = Instant::now() + LIST_EVERY;
        }
        let order = if *active {
            match timeout_at(due, orders.recv()).await {
                Ok(order) => order?,
                Err(_) => continue,
            }
        } else {
            orders.recv().await?
        };
        match order {
            Order::Chats => {}
            Order::List => due = Instant::now(),
            Order::Active(now) => {
                if now && !*active {
                    // After a pause a dead connection can look alive
                    if !answers(connection).await {
                        *active = true;
                        return Some("no answer after a pause".into());
                    }
                    due = Instant::now();
                }
                *active = now;
                // In the background nobody asks for chats either
                shared.asks.store(now, Ordering::Relaxed);
                shared.grown(None);
            }
            Order::Front(name) => {
                shared.list.lock().unwrap().front = name;
                shared.publish(listener);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pane(command: &str, screen: &str) -> Pane {
        Pane { command: command.into(), title: String::new(), screen: screen.into() }
    }

    const BOX: &str = "● Done.\n\n──────────────────\n❯ \n──────────────────\n  ? for shortcuts\n";

    #[test]
    fn a_message_goes_only_into_the_message_box() {
        assert_eq!(pane("claude", BOX).takes_messages(), Ok(()));
        for shell in ["bash", "-zsh"] {
            assert_eq!(pane(shell, BOX).takes_messages(), Err(ActError::NoMessageBox));
        }
        assert_eq!(pane("claude", "$ ls\n").takes_messages(), Err(ActError::NoMessageBox));
        let asks = "────────\n Bash command\n\n   ls\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n\n Esc to cancel\n";
        assert_eq!(pane("claude", asks).takes_messages(), Err(ActError::Asks));
        assert!(matches!(pane("claude", asks).look().asking, Asking::Permission { .. }));
        // A question this app does not read
        let menu = "────────\n Which colour?\n ❯ 1. Red\n   2. Blue\n\n Enter to select · Tab/Arrow keys to navigate · Esc to cancel\n";
        assert_eq!(pane("claude", menu).takes_messages(), Err(ActError::Asks));
        assert_eq!(pane("claude", menu).look().asking, Asking::Unclear);
    }

    #[test]
    fn a_message_has_no_keys_in_it() {
        assert_eq!(clean(" a\u{1b}[201~\r\nb\tc\u{9b}\n").as_deref(), Some("a[201~\nb\tc"));
        assert_eq!(clean(" \u{3}\n"), None);
    }

    #[test]
    fn only_the_host_part_of_a_command_is_used() {
        let press = on_host(tmux::send_keys_argv(&key("it's"), None, "1", NOT_HERE));
        assert_eq!(press, r"tmux send-keys -t '=it'\''s:' '1'");
        assert_eq!(on_host(tmux::send_keys_argv(&key("a"), Some("%7"), "Escape", NOT_HERE)), "tmux send-keys -t '%7' 'Escape'");
    }
}
