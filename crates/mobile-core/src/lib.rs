//! SSH connection and terminal stream for the iPad app.
uniffi::setup_scaffolding!();

struct Probe;
impl russh::client::Handler for Probe {
    type Error = russh::Error;
}

#[uniffi::export]
pub fn probe(host: String, port: u16) -> bool {
    let Ok(rt) = tokio::runtime::Runtime::new() else { return false };
    rt.block_on(russh::client::connect(Default::default(), (host, port), Probe)).is_ok()
}
