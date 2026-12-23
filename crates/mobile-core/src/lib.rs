//! SSH connection and terminal stream for the iPad app: one [`Session`] is one connection that
//! attaches to one tmux session. The app gives it a [`Listener`] and makes a new `Session` to
//! reattach; tmux keeps the state on the host.
//!
//! Log lines name steps and errors only, never the host, user, session or any key.

mod session;

pub use session::Session;

use russh::keys::{Algorithm, HashAlg, PrivateKey, ssh_key::LineEnding};

uniffi::setup_scaffolding!();

/// Where to attach. No `Debug`: it holds the private key.
#[derive(Clone, uniffi::Record)]
pub struct Target {
    pub host: String,
    pub port: u16,
    pub user: String,
    /// tmux session name, matched exactly
    pub session: String,
    /// OpenSSH private key text
    pub private_key: String,
    /// The host key the user accepted (OpenSSH public key text); `None` on the first connection
    pub host_key: Option<String>,
}

/// Why a [`Session`] is over. Each session reports exactly one.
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
