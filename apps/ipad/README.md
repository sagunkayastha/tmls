# tmls for iPad

Phase 0: attaches to one tmux session over SSH, in a native terminal. iPadOS 17 or later.

- `../../crates/mobile-core` (Rust): SSH with [russh](https://github.com/Eugeny/russh), host key check, terminal stream
- `tmls` (SwiftUI): the screens, with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) as the terminal
- `bindings.sh`: writes `tmls/Generated` and `MobileCoreFFI`; run it after a change to mobile-core's public functions

The host needs sshd with an Ed25519 or ECDSA host key (RSA only does not work) and tmux in the `PATH` of
`ssh HOST tmux`. The iPad makes its own Ed25519 key; its private part stays in the Keychain.

## Build

A push to the `ipad` branch runs `.github/workflows/ipad.yml`: the tests against a real sshd and tmux on
Linux, the unsigned `tmls.ipa` as an artifact, and `ui-test.sh`, which attaches the real app in an iPad simulator.

On Linux: `cargo test -p mobile-core` needs `/usr/sbin/sshd`, `ssh-keygen`, `pgrep` and `tmux`, and a user other than root.

## Install

The `.ipa` is unsigned: a sideloading tool signs it with an Apple Account. It has no extensions and asks for
no entitlements, so a free account is enough; it then runs for 7 days. A cable install works, nothing in the
app depends on the tool. Sign it with the same account and bundle ID each time to update in place.

## Test list for a real iPad

[TEST.md](TEST.md)
