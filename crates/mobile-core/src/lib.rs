//! The iPad app without its screens. A [`HostLink`] is the connection to one host: it lists the
//! tmux sessions, reads permission dialogs, answers them, sends messages and reads chats. A
//! [`Session`] is a terminal attached to one tmux session, on a connection of its own, so that a
//! busy terminal never holds up the list. The app makes a new `Session` to reattach; tmux keeps
//! the state on the host.
//!
//! Log lines name steps and errors only, never the host, user, session or any key.

mod chat;
mod connection;
mod dialog;
mod elsewhere;
mod files;
mod home;
mod link;
mod message_box;
mod places;
mod session;
mod writing;

pub use chat::{ChatItem, ChatKind};
pub use dialog::{Asking, Choice, Dialog};
pub use files::{HostFile, paths_in};
pub use home::{FileBlock, FileItem, GroupFiles};
pub use link::{ActError, Answer, Answered, Chat, HostLink, HostListener, HostState, Look, SessionRow, SessionState};
pub use places::{Place, Places, Starter};
pub use session::Session;

use russh::keys::{Algorithm, HashAlg, PrivateKey, ssh_key::LineEnding};

uniffi::setup_scaffolding!();

/// How to reach a host. No `Debug`: it holds the private key.
#[derive(Clone, uniffi::Record)]
pub struct Login {
    pub host: String,
    /// Another address of the same computer, for when it does not answer at `host`
    pub second: Option<String>,
    pub port: u16,
    pub user: String,
    /// OpenSSH private key text
    pub private_key: String,
    /// The host key the user accepted (OpenSSH public key text); `None` on the first connection
    pub host_key: Option<String>,
    /// A computer that reaches the host when this device does not
    pub through: Option<Jump>,
}

/// A computer that passes the connection on (`ssh -J`), signed in to with the same key. It sees only
/// what is encrypted for the host behind it.
#[derive(Clone, uniffi::Record)]
pub struct Jump {
    pub host: String,
    pub second: Option<String>,
    pub port: u16,
    pub user: String,
    /// `None`: not accepted yet, so it is not used
    pub host_key: Option<String>,
}

/// Where to attach
#[derive(Clone, uniffi::Record)]
pub struct Target {
    pub login: Login,
    /// tmux session name, matched exactly
    pub session: String,
    /// What shows it instead of tmux here ([`SessionRow::attach`])
    pub command: Option<String>,
}

/// Why a [`Session`] is over (each reports exactly one), or why a host cannot be listed.
#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum CloseReason {
    /// No host key accepted yet: show the fingerprint, ask, then connect again with `key`
    HostKeyUnknown { key: String, fingerprint: String },
    /// The host shows another key than the accepted one. Nothing was sent to it
    HostKeyChanged { fingerprint: String, accepted: String },
    /// The host does not accept this iPad's key for this user
    KeyRefused,
    /// The remote command is over: detached, session ended, or there is no such session
    Ended { status: Option<u32> },
    /// No connection could be made
    Unreachable { detail: String },
    /// The connection was up and dropped; attach again
    Lost { detail: String },
    /// A field of the target is not usable
    BadInput { detail: String },
    /// The app called [`Session::close`]
    Closed,
}

/// Called from a background thread, in order.
#[uniffi::export(with_foreign)]
pub trait Listener: Send + Sync {
    fn log(&self, line: String);
    /// The terminal is open and the attach command was accepted
    fn attached(&self);
    fn output(&self, data: Vec<u8>);
    fn closed(&self, reason: CloseReason);
}

/// A new Ed25519 key. No `Debug`: it holds the private key.
#[derive(uniffi::Record)]
pub struct KeyPair {
    pub private_key: String,
    /// The line for `authorized_keys`
    pub public_key: String,
}

#[derive(Debug, uniffi::Error)]
pub enum KeyError {
    Failed { detail: String },
}

impl std::fmt::Display for KeyError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let KeyError::Failed { detail } = self;
        write!(f, "key: {detail}")
    }
}

impl std::error::Error for KeyError {}

#[uniffi::export]
pub fn generate_key(comment: String) -> Result<KeyPair, KeyError> {
    let failed = |e: russh::keys::ssh_key::Error| KeyError::Failed { detail: e.to_string() };
    let mut key = PrivateKey::random(&mut rand::rng(), Algorithm::Ed25519).map_err(failed)?;
    key.set_comment(comment);
    Ok(KeyPair {
        private_key: key.to_openssh(LineEnding::LF).map_err(failed)?.to_string(),
        public_key: key.public_key().to_openssh().map_err(failed)?,
    })
}

/// `SHA256:…` as `ssh-keygen -l` shows it
pub(crate) fn fingerprint(key: &russh::keys::PublicKey) -> String {
    key.fingerprint(HashAlg::Sha256).to_string()
}
