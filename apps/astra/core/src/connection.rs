//! What every connection to a host shares: the host key check, signing in, running one command.

use std::borrow::Cow;
use std::pin::pin;
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;

use russh::ChannelMsg;
use russh::client::{self, AuthResult, Handle};
use russh::keys::{PrivateKey, PrivateKeyWithHashAlg, PublicKey, PublicKeyOrCertificate};
use tokio::runtime::Runtime;
use tokio::time::timeout;

use crate::{CloseReason, Login, fingerprint};

pub(crate) const CONNECT_LIMIT: Duration = Duration::from_secs(12);
/// So long the first address is tried alone
const HEAD_START: Duration = Duration::from_millis(1500);
pub(crate) const CHECK_LIMIT: Duration = Duration::from_secs(3);
/// More than this from one command is not an answer to anything the app asks
const OUTPUT_LIMIT: usize = 32 << 20;

pub(crate) static RUNTIME: LazyLock<Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .expect("start the network threads")
});

pub(crate) type Connection = Handle<HostKeyCheck>;

/// Decides on the host key before anything about the user is sent.
pub(crate) struct HostKeyCheck {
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
pub(crate) fn quote(text: &str) -> String {
    format!("'{}'", text.replace('\'', r"'\''"))
}

/// Signs in at the first of the login's addresses that is the host. Both must show the same key: in
/// another network a stranger's computer can have the first address.
pub(crate) async fn reach(login: Login, log: &(dyn Fn(&str) + Send + Sync)) -> Result<Connection, CloseReason> {
    let Some(second) = login.second.clone() else { return attempt(login, log).await };
    let mut first = pin!(attempt(login.clone(), log));
    let mut second = pin!(async {
        log("trying the second address");
        attempt(Login { host: second, ..login }, log).await
    });
    let mut missed = match timeout(HEAD_START, &mut first).await {
        Ok(Err(why)) if not_there(&why) => Some(why),
        Ok(done) => return done,
        Err(_) => None,
    };
    if missed.is_none() {
        tokio::select! {
            done = &mut first => match done {
                Err(why) if not_there(&why) => missed = Some(why),
                done => return done,
            },
            done = &mut second => return match done {
                Err(there) if not_there(&there) => match first.await {
                    Err(here) if not_there(&here) => Err(neither(here, there)),
                    done => done,
                },
                done => done,
            },
        }
    }
    match (missed, second.await) {
        (Some(here), Err(there)) if not_there(&there) => Err(neither(here, there)),
        (_, done) => done,
    }
}

/// The host may still answer at its other address
fn not_there(why: &CloseReason) -> bool {
    matches!(why, CloseReason::Unreachable { .. } | CloseReason::HostKeyChanged { .. })
}

fn neither(here: CloseReason, there: CloseReason) -> CloseReason {
    match (here, there) {
        (_, changed @ CloseReason::HostKeyChanged { .. }) => changed,
        // Away from home this is no reason to stop trying
        (CloseReason::HostKeyChanged { .. }, CloseReason::Unreachable { detail }) => CloseReason::Unreachable {
            detail: format!("another computer answers at the first address; second address: {detail}"),
        },
        (CloseReason::Unreachable { detail: first }, CloseReason::Unreachable { detail }) => {
            CloseReason::Unreachable { detail: format!("{first}; second address: {detail}") }
        }
        (here, _) => here,
    }
}

async fn attempt(login: Login, log: &(dyn Fn(&str) + Send + Sync)) -> Result<Connection, CloseReason> {
    let late = || Err(CloseReason::Unreachable { detail: format!("no answer in {} s", CONNECT_LIMIT.as_secs()) });
    timeout(CONNECT_LIMIT, sign_in(login, log)).await.unwrap_or_else(|_| late())
}

/// Connects to `login.host`, checks the host key and signs in. `log` gets steps only.
async fn sign_in(login: Login, log: &(dyn Fn(&str) + Send + Sync)) -> Result<Connection, CloseReason> {
    let bad = |detail: &str| CloseReason::BadInput { detail: detail.into() };
    let unreachable = |e: russh::Error| CloseReason::Unreachable { detail: e.to_string() };
    if login.host.is_empty() || login.user.is_empty() {
        return Err(bad("host or user is empty"));
    }
    let key = PrivateKey::from_openssh(&login.private_key).map_err(|_| bad("this iPad's key"))?;
    let accepted = match &login.host_key {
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
    log("connecting");
    let mut handle = match client::connect(Arc::new(config), (login.host.as_str(), login.port), check).await {
        Ok(handle) => handle,
        Err(e) => return Err(refusal.lock().unwrap().take().unwrap_or_else(|| unreachable(e))),
    };

    log("host key accepted, signing in");
    let key = PrivateKeyWithHashAlg::new(Arc::new(key), None);
    match handle.authenticate_publickey(login.user, key).await {
        Ok(AuthResult::Success) => Ok(handle),
        Ok(AuthResult::Failure { .. }) => Err(CloseReason::KeyRefused),
        Err(e) => Err(unreachable(e)),
    }
}

/// What a command printed, and its exit status if it had one
pub(crate) struct Ran {
    pub out: Vec<u8>,
    pub status: Option<u32>,
}

/// Runs `command` in the host's shell with `input` as its stdin, on a channel of its own.
/// An error is about the connection, never about the command.
pub(crate) async fn exec(connection: &Connection, command: &str, input: Vec<u8>, limit: Duration) -> Result<Ran, String> {
    let work = async {
        let channel = connection.channel_open_session().await.map_err(|e| e.to_string())?;
        channel.exec(true, command).await.map_err(|e| e.to_string())?;
        let (mut output, stdin) = channel.split();
        let write = async {
            if !input.is_empty() {
                // A command that ends without reading its input is not a dropped connection
                let _ = stdin.data_bytes(input).await;
            }
            let _ = stdin.eof().await;
        };
        let read = async {
            let mut ran = Ran { out: Vec::new(), status: None };
            while let Some(message) = output.wait().await {
                match message {
                    ChannelMsg::Data { data } if ran.out.len() < OUTPUT_LIMIT => ran.out.extend_from_slice(&data),
                    ChannelMsg::ExitStatus { exit_status } => ran.status = Some(exit_status),
                    ChannelMsg::Failure => return Err("the host runs no commands".to_string()),
                    ChannelMsg::Close => break,
                    _ => {}
                }
            }
            if ran.status.is_none() && connection.is_closed() { Err("connection dropped".into()) } else { Ok(ran) }
        };
        tokio::join!(write, read).1
    };
    timeout(limit, work).await.unwrap_or_else(|_| Err(format!("no answer in {} s", limit.as_secs())))
}
