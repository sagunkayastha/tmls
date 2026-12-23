use std::borrow::Cow;
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;

use russh::client::{self, AuthResult, Handle};
use russh::keys::{PrivateKey, PrivateKeyWithHashAlg, PublicKey, PublicKeyOrCertificate};
use russh::{ChannelMsg, ChannelReadHalf, ChannelWriteHalf};
use tokio::runtime::Runtime;
use tokio::sync::{Notify, mpsc};
use tokio::time::timeout;

use crate::{CloseReason, Listener, Target, fingerprint};

const CONNECT_LIMIT: Duration = Duration::from_secs(12);
const CHECK_LIMIT: Duration = Duration::from_secs(3);

static RUNTIME: LazyLock<Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .expect("start the network threads")
});

enum Command {
    Write(Vec<u8>),
    Resize(u32, u32),
    Check,
}

/// One connection attached to one tmux session. No method waits.
#[derive(uniffi::Object)]
pub struct Session {
    commands: mpsc::UnboundedSender<Command>,
    cancel: Arc<Notify>,
}

#[uniffi::export]
impl Session {
    /// Connects and attaches in the background; everything else comes through `listener`.
    #[uniffi::constructor]
    pub fn start(target: Target, cols: u32, rows: u32, listener: Arc<dyn Listener>) -> Arc<Self> {
        let (commands, receiver) = mpsc::unbounded_channel();
        let cancel = Arc::new(Notify::new());
        let cancelled = cancel.clone();
        RUNTIME.spawn(async move {
            let reason = tokio::select! {
                reason = run(target, (cols, rows), receiver, listener.clone()) => reason,
                _ = cancelled.notified() => CloseReason::Closed,
            };
            listener.closed(reason);
        });
        Arc::new(Self { commands, cancel })
    }

    /// Keyboard input. Dropped while not attached, so that nothing typed blindly arrives later.
    pub fn write(&self, data: Vec<u8>) {
        let _ = self.commands.send(Command::Write(data));
    }

    pub fn resize(&self, cols: u32, rows: u32) {
        let _ = self.commands.send(Command::Resize(cols, rows));
    }

    /// Asks the host for a sign of life; without one in 3 s the session closes as `Lost`.
    /// For the return from the background, where a dead connection can look alive.
    pub fn check(&self) {
        let _ = self.commands.send(Command::Check);
    }

    pub fn close(&self) {
        self.cancel.notify_one();
    }
}

/// Decides on the host key before anything about the user is sent.
struct HostKeyCheck {
    accepted: Option<PublicKey>,
    /// Why the key was turned down
    refusal: Arc<Mutex<Option<CloseReason>>>,
}

impl client::Handler for HostKeyCheck {
    type Error = russh::Error;

    async fn check_server_key(&mut self, shown: &PublicKeyOrCertificate) -> Result<bool, Self::Error> {
        let shown = shown.public_key();
        let refusal = match &self.accepted {
            Some(accepted) if accepted.key_data() == shown.key_data() => return Ok(true),
            Some(accepted) => CloseReason::HostKeyChanged {
                fingerprint: fingerprint(&shown),
                accepted: fingerprint(accepted),
            },
            None => CloseReason::HostKeyUnknown {
                key: shown.to_openssh().map_err(russh::keys::Error::from)?,
                fingerprint: fingerprint(&shown),
            },
        };
        *self.refusal.lock().unwrap() = Some(refusal);
        Ok(false)
    }
}

/// `text` as one word for the host's shell
fn quote(text: &str) -> String {
    format!("'{}'", text.replace('\'', r"'\''"))
}

/// Same command as the desktop's attach; `-u` because ssh without a login often has no UTF-8 locale
fn attach_command(session: &str) -> Result<String, CloseReason> {
    // tmux itself never keeps ':' or '.' in a name; in a target they would mean a window or pane
    if session.is_empty() || session.contains(|c: char| c.is_control() || c == ':' || c == '.') {
        return Err(CloseReason::BadInput { detail: "session name".into() });
    }
    Ok(format!("tmux -u attach -t {}", quote(&format!("={session}"))))
}

async fn run(
    target: Target,
    size: (u32, u32),
    mut commands: mpsc::UnboundedReceiver<Command>,
    listener: Arc<dyn Listener>,
) -> CloseReason {
    let opened = match timeout(CONNECT_LIMIT, open(target, size, &listener)).await {
        Ok(Ok(opened)) => opened,
        Ok(Err(reason)) => return reason,
        Err(_) => return CloseReason::Unreachable { detail: "no answer in 12 s".into() },
    };
    let (handle, mut output, input) = opened;
    // From the time before the terminal was there only the last size counts
    let mut resized = None;
    while let Ok(command) = commands.try_recv() {
        if let Command::Resize(cols, rows) = command {
            resized = Some((cols, rows));
        }
    }
    listener.log("attached".into());
    listener.attached();
    // Both at once: a full send window must not stop the reading
    tokio::select! {
        reason = read(&mut output, &listener) => reason,
        reason = send(&handle, &input, resized, commands) => reason,
    }
}

type Opened = (Handle<HostKeyCheck>, ChannelReadHalf, ChannelWriteHalf<client::Msg>);

async fn open(target: Target, (cols, rows): (u32, u32), listener: &Arc<dyn Listener>) -> Result<Opened, CloseReason> {
    let bad = |detail: &str| CloseReason::BadInput { detail: detail.into() };
    let unreachable = |e: russh::Error| CloseReason::Unreachable { detail: e.to_string() };
    let command = attach_command(&target.session)?;
    if target.host.is_empty() || target.user.is_empty() {
        return Err(bad("host or user is empty"));
    }
    let key = PrivateKey::from_openssh(&target.private_key).map_err(|_| bad("this iPad's key"))?;
    let accepted = match &target.host_key {
        Some(text) => Some(PublicKey::from_openssh(text).map_err(|_| bad("accepted host key"))?),
        None => None,
    };

    let mut config = client::Config::default();
    config.nodelay = true;
    config.keepalive_interval = Some(Duration::from_secs(15));
    if let Some(accepted) = &accepted {
        // Ask for the accepted kind of key first: a host with several kinds is not a changed host
        let kind = accepted.algorithm();
        let mut kinds = config.preferred.key.to_vec();
        kinds.sort_by_key(|k| *k != kind);
        config.preferred.key = Cow::Owned(kinds);
    }
    let refusal = Arc::new(Mutex::new(None));
    let check = HostKeyCheck { accepted, refusal: refusal.clone() };
    listener.log("connecting".into());
    let mut handle = match client::connect(Arc::new(config), (target.host.as_str(), target.port), check).await {
        Ok(handle) => handle,
        Err(e) => return Err(refusal.lock().unwrap().take().unwrap_or_else(|| unreachable(e))),
    };

    listener.log("host key accepted, signing in".into());
    let key = PrivateKeyWithHashAlg::new(Arc::new(key), None);
    match handle.authenticate_publickey(target.user, key).await {
        Ok(AuthResult::Success) => {}
        Ok(AuthResult::Failure { .. }) => return Err(CloseReason::KeyRefused),
        Err(e) => return Err(unreachable(e)),
    }

    listener.log("signed in, opening the terminal".into());
    let channel = handle.channel_open_session().await.map_err(unreachable)?;
    channel.request_pty(true, "xterm-256color", cols, rows, 0, 0, &[]).await.map_err(unreachable)?;
    channel.exec(true, command).await.map_err(unreachable)?;
    let (mut output, input) = channel.split();
    // One answer for the terminal, one for the command
    for _ in 0..2 {
        loop {
            match output.wait().await {
                Some(ChannelMsg::Success) => break,
                Some(ChannelMsg::Failure) => return Err(CloseReason::Ended { status: None }),
                Some(_) => {}
                None => return Err(CloseReason::Unreachable { detail: "closed while opening the terminal".into() }),
            }
        }
    }
    Ok((handle, output, input))
}

async fn read(output: &mut ChannelReadHalf, listener: &Arc<dyn Listener>) -> CloseReason {
    let mut ended = None;
    while let Some(message) = output.wait().await {
        match message {
            ChannelMsg::Data { data } | ChannelMsg::ExtendedData { data, .. } => listener.output(data.to_vec()),
            ChannelMsg::ExitStatus { exit_status } => ended = Some(CloseReason::Ended { status: Some(exit_status) }),
            ChannelMsg::ExitSignal { .. } => ended = Some(CloseReason::Ended { status: None }),
            ChannelMsg::Close => break,
            _ => {}
        }
    }
    ended.unwrap_or(CloseReason::Lost { detail: "connection dropped".into() })
}

async fn send(
    handle: &Handle<HostKeyCheck>,
    input: &ChannelWriteHalf<client::Msg>,
    resized: Option<(u32, u32)>,
    mut commands: mpsc::UnboundedReceiver<Command>,
) -> CloseReason {
    let lost = |detail: &str| CloseReason::Lost { detail: detail.into() };
    if let Some((cols, rows)) = resized
        && input.window_change(cols, rows, 0, 0).await.is_err()
    {
        return lost("connection dropped");
    }
    while let Some(command) = commands.recv().await {
        let sent = match command {
            Command::Write(data) => input.data_bytes(data).await,
            Command::Resize(cols, rows) => input.window_change(cols, rows, 0, 0).await,
            Command::Check => match timeout(CHECK_LIMIT, handle.send_ping()).await {
                Ok(sent) => sent,
                Err(_) => return lost("no answer in 3 s"),
            },
        };
        if sent.is_err() {
            // The reading side knows better why, if it is an orderly end
            tokio::time::sleep(Duration::from_millis(500)).await;
            return lost("connection dropped");
        }
    }
    // The app let go of the session
    CloseReason::Closed
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_attach_command_quotes_the_name() {
        assert_eq!(attach_command("work").unwrap(), "tmux -u attach -t '=work'");
        assert_eq!(attach_command("it's $(x)").unwrap(), r"tmux -u attach -t '=it'\''s $(x)'");
        for bad in ["", "a:1", "a.b", "a\nb"] {
            assert!(attach_command(bad).is_err(), "{bad:?}");
        }
    }
}
