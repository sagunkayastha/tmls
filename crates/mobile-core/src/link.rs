//! One host: its connection, its session list, and everything the app does to a session without
//! a terminal. Every action opens a channel of its own on the one connection.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use client_core::detect::{self, AgentState};
use client_core::{HostSnapshot, KITTY, LISTING_SCRIPT, Seen, SessionInfo, SessionKey, Status, tmux};
use tokio::sync::{Notify, mpsc};
use tokio::time::{Instant, sleep, timeout, timeout_at};

use crate::chat::{Conversation, read_script};
use crate::connection::{CHECK_LIMIT, CONNECT_LIMIT, Connection, RUNTIME, exec, quote, sign_in};
use crate::{Asking, ChatItem, CloseReason, Dialog, Home, Login, dialog, home};

const LIST_EVERY: Duration = Duration::from_secs(5);
const LIST_LIMIT: Duration = Duration::from_secs(20);
const ACT_LIMIT: Duration = Duration::from_secs(8);
const CHAT_LIMIT: Duration = Duration::from_secs(30);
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
}

/// Called from a background thread, in order.
#[uniffi::export(with_foreign)]
pub trait HostListener: Send + Sync {
    fn log(&self, line: String);
    fn state(&self, state: HostState);
    fn sessions(&self, rows: Vec<SessionRow>);
}

#[derive(Debug, PartialEq, uniffi::Error)]
pub enum ActError {
    NotConnected,
    /// The connection failed on the way: whether it was done is not known
    Dropped,
    /// The host said no
    Failed { detail: String },
    /// It waits for an answer: a message would answer it
    Asks,
    /// The agent has no message box on its screen
    NoMessageBox,
    /// There is nothing to send, or not to a session
    BadInput,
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
}

#[derive(Default)]
struct List {
    seen: Seen,
    last: Option<HostSnapshot>,
    /// The session the user has in front of them
    front: Option<String>,
}

#[derive(Default)]
struct Shared {
    connection: Mutex<Option<Arc<Connection>>>,
    list: Mutex<List>,
}

impl Shared {
    fn connection(&self) -> Result<Arc<Connection>, ActError> {
        self.connection.lock().unwrap().clone().ok_or(ActError::NotConnected)
    }

    fn publish(&self, listener: &Arc<dyn HostListener>) {
        let mut list = self.list.lock().unwrap();
        let List { seen, last, front } = &mut *list;
        let Some(snapshot) = last else { return };
        seen.apply(snapshot);
        if let Some(name) = front {
            let key = key(name);
            seen.opened(&key);
            seen.looked(&key);
            seen.apply(snapshot);
        }
        seen.forget_missing(snapshot);
        // Claude outside tmux has nothing to attach to or to type into
        let rows = snapshot.sessions.iter().filter(|s| s.key.host != KITTY).map(|s| row(s, seen)).collect();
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
    }
}

/// client-core's builders give a whole ssh command line; its last word is what the host runs.
fn on_host(mut argv: Vec<String>) -> String {
    argv.pop().unwrap_or_default()
}

/// `script` read by sh, whatever the user's own shell is
fn sh(script: &str) -> String {
    format!("sh -c {}", quote(script))
}

/// Runs on the network threads, and to its end even when the caller stops waiting
async fn finish<T: Send + 'static>(work: impl Future<Output = Result<T, ActError>> + Send + 'static) -> Result<T, ActError> {
    RUNTIME.spawn(work).await.unwrap_or(Err(ActError::Dropped))
}

async fn run(connection: &Connection, command: &str, input: Vec<u8>, limit: Duration) -> Result<String, ActError> {
    let ran = exec(connection, command, input, limit).await.map_err(|_| ActError::Dropped)?;
    let out = String::from_utf8_lossy(&ran.out).into_owned();
    match ran.status {
        Some(0) => Ok(out),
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
    async fn read(connection: &Connection, target: &str) -> Result<Pane, ActError> {
        let t = quote(target);
        let script = format!(
            "tmux -u display-message -p -t {t} '#{{pane_current_command}}' && tmux -u display-message -p -t {t} '#{{pane_title}}' && tmux -u capture-pane -p -t {t}"
        );
        let out = run(connection, &sh(&script), Vec::new(), ACT_LIMIT).await?;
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

async fn still_up(connection: &Connection, target: &str, seen: &Dialog) -> Result<bool, ActError> {
    Ok(dialog::permission(&Pane::read(connection, target).await?.screen).as_ref() == Some(seen))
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
        let _ = self.orders.send(Order::List);
    }

    /// False while the app is in the background: no list, no new connection
    pub fn set_active(&self, active: bool) {
        let _ = self.orders.send(Order::Active(active));
    }

    /// The session the user is looking at: it never counts as unread or as done unseen
    pub fn set_front(&self, name: Option<String>) {
        let _ = self.orders.send(Order::Front(name));
    }

    pub fn close(&self) {
        self.cancel.notify_one();
    }

    /// What a Claude session shows right now
    pub async fn look(&self, name: String, pane: Option<String>) -> Result<Look, ActError> {
        let connection = self.shared.connection()?;
        finish(async move { Ok(Pane::read(&connection, &tmux::pane_target(&key(&name), pane.as_deref())).await?.look()) })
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
        let orders = self.orders.clone();
        finish(async move {
            let key = key(&name);
            let target = tmux::pane_target(&key, pane.as_deref());
            if !still_up(&connection, &target, &seen).await? {
                let _ = orders.send(Order::List);
                return Ok(Answered::Changed);
            }
            let press = on_host(tmux::send_keys_argv(&key, pane.as_deref(), &keys, NOT_HERE));
            run(&connection, &press, Vec::new(), ACT_LIMIT).await?;
            let mut answered = Answered::Unconfirmed;
            for _ in 0..10 {
                sleep(Duration::from_millis(200)).await;
                if !still_up(&connection, &target, &seen).await? {
                    answered = Answered::Done;
                    break;
                }
            }
            let _ = orders.send(Order::List);
            Ok(answered)
        })
        .await
    }

    /// Types a message into Claude's message box and sends it. Not while it asks something.
    pub async fn send(&self, name: String, pane: Option<String>, text: String) -> Result<(), ActError> {
        let text = clean(&text).ok_or(ActError::BadInput)?;
        let connection = self.shared.connection()?;
        let orders = self.orders.clone();
        finish(async move {
            let target = tmux::pane_target(&key(&name), pane.as_deref());
            Pane::read(&connection, &target).await?.takes_messages()?;
            let script = tmux::send_text_script(&target, &tmux::buffer_name());
            run(&connection, &sh(&script), text.into_bytes(), ACT_LIMIT).await?;
            let _ = orders.send(Order::List);
            Ok(())
        })
        .await
    }

    /// Stops Claude's turn. True when it was sent: only while Claude works, because the same key
    /// means No to a dialog.
    pub async fn interrupt(&self, name: String, pane: Option<String>) -> Result<bool, ActError> {
        let connection = self.shared.connection()?;
        let orders = self.orders.clone();
        finish(async move {
            let key = key(&name);
            let look = Pane::read(&connection, &tmux::pane_target(&key, pane.as_deref())).await?.look();
            if !look.working || look.asking != Asking::Nothing {
                return Ok(false);
            }
            let press = on_host(tmux::send_keys_argv(&key, pane.as_deref(), "Escape", NOT_HERE));
            run(&connection, &press, Vec::new(), ACT_LIMIT).await?;
            let _ = orders.send(Order::List);
            Ok(true)
        })
        .await
    }

    /// Reads the user's day from the files in `folder` on the host; `~/` in front is the home folder.
    pub async fn home(&self, folder: String) -> Result<Home, ActError> {
        let script = home::read_script(&folder).ok_or(ActError::BadInput)?;
        let connection = self.shared.connection()?;
        finish(async move { Ok(home::parse(&run(&connection, &sh(&script), Vec::new(), CHAT_LIMIT).await?)) }).await
    }

    /// The conversation with this id ([`SessionRow::chat`]). Reads nothing yet.
    pub fn chat(&self, id: String) -> Arc<Chat> {
        Arc::new(Chat { id, shared: self.shared.clone(), conversation: Arc::default() })
    }
}

/// One Claude conversation, read bit by bit. It survives a dropped connection.
#[derive(uniffi::Object)]
pub struct Chat {
    id: String,
    shared: Arc<Shared>,
    conversation: Arc<tokio::sync::Mutex<Conversation>>,
}

#[uniffi::export]
impl Chat {
    /// Reads what is new. The whole conversation when something changed, else `None`.
    pub async fn refresh(&self) -> Result<Option<Vec<ChatItem>>, ActError> {
        let connection = self.shared.connection()?;
        let (id, conversation) = (self.id.clone(), self.conversation.clone());
        finish(async move {
            let mut conversation = conversation.lock().await;
            let script = read_script(&id, conversation.next).ok_or(ActError::BadInput)?;
            let out = run(&connection, &sh(&script), Vec::new(), CHAT_LIMIT).await?;
            Ok(conversation.take(&out).then(|| conversation.items()))
        })
        .await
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
        let reason = match timeout(CONNECT_LIMIT, sign_in(login.clone(), &log)).await {
            Ok(Ok(connection)) => {
                failures = 0;
                let connection = Arc::new(connection);
                *shared.connection.lock().unwrap() = Some(connection.clone());
                let ended = list(&connection, &mut orders, &mut active, shared, listener).await;
                shared.connection.lock().unwrap().take();
                match ended {
                    Some(detail) => CloseReason::Lost { detail },
                    None => return,
                }
            }
            Ok(Err(reason)) => reason,
            Err(_) => CloseReason::Unreachable { detail: "no answer in 12 s".into() },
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

/// An order while there is no connection
fn note(order: Order, active: &mut bool, shared: &Shared) {
    match order {
        Order::List => {}
        Order::Active(now) => *active = now,
        Order::Front(name) => shared.list.lock().unwrap().front = name,
    }
}

/// Lists while the connection holds. Why it ended, or `None` when the app let go of the link.
async fn list(
    connection: &Connection,
    orders: &mut mpsc::UnboundedReceiver<Order>,
    active: &mut bool,
    shared: &Shared,
    listener: &Arc<dyn HostListener>,
) -> Option<String> {
    let mut due = Instant::now();
    let mut shown = None;
    loop {
        if *active && Instant::now() >= due {
            let ran = match exec(connection, "sh -s", LISTING_SCRIPT.into(), LIST_LIMIT).await {
                Ok(ran) => ran,
                Err(detail) => return Some(detail),
            };
            let snapshot = client_core::parse_listing(HOST, &String::from_utf8_lossy(&ran.out));
            let state = if snapshot.online {
                HostState::Online
            } else {
                HostState::NoList { detail: snapshot.error.clone().unwrap_or_default() }
            };
            if snapshot.online {
                shared.list.lock().unwrap().last = Some(snapshot);
                shared.publish(listener);
            }
            if shown.as_ref() != Some(&state) {
                listener.log(if state == HostState::Online { "listed".into() } else { "no list from the host".into() });
                listener.state(state.clone());
                shown = Some(state);
            }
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
            Order::List => due = Instant::now(),
            Order::Active(now) => {
                if now && !*active {
                    // After a pause a dead connection can look alive
                    if !matches!(timeout(CHECK_LIMIT, connection.send_ping()).await, Ok(Ok(()))) {
                        *active = true;
                        return Some("no answer after a pause".into());
                    }
                    due = Instant::now();
                }
                *active = now;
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
