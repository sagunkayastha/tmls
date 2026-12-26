# tmls for iPad

The tmux sessions of several hosts over SSH, in one list: which wait for you, which work, which are done.
A Claude Code session opens as a chat with its questions to approve or reject, every session as a terminal.
iPadOS 26 or later.

- `../../crates/mobile-core` (Rust): SSH with [russh](https://github.com/Eugeny/russh), host key check, session list, chat,
  questions, terminal stream
- `tmls` (SwiftUI): the screens, with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) as the terminal
- `bindings.sh`: writes `tmls/Generated` and `MobileCoreFFI`; run it after a change to mobile-core's public functions

The host needs sshd with an Ed25519 or ECDSA host key (RSA only does not work) and tmux in the `PATH` of
`ssh HOST tmux`; Homebrew's folder on a Mac is not in it by itself. The iPad makes its own Ed25519 key; its private part stays in the Keychain.

## Questions

Approve is offered only for a permission question of Claude Code that the app reads for certain. It reads the
screen again before it sends the key, and sends nothing if the question changed. Everything else, such as
a question with options to pick from, is answered in the terminal. So are Codex and opencode, which have no chat here yet.

## Build

A push to the `ipad` branch runs `.github/workflows/ipad.yml`: the tests against a real sshd and tmux on
Linux, the unsigned `tmls.ipa` as an artifact, and `ui-test.sh`, which runs the real app in an iPad simulator against two
throwaway hosts with made-up sessions: a short look by default, `[full]` in the commit text for all of it.

On Linux: `cargo test -p mobile-core` needs `/usr/sbin/sshd`, `ssh-keygen`, `pgrep` and `tmux`, and a user other than root.

## Install

The `.ipa` is unsigned: a sideloading tool signs it with an Apple Account. It has no extensions and asks for
no entitlements, so a free account is enough; it then runs for 7 days. A cable install works, nothing in the
app depends on the tool. Sign it with the same account and bundle ID each time to update in place.

## Test list for a real iPad

[TEST.md](TEST.md)

## Links to a session

`tmls://session/COMPUTER/SESSION` opens the chat of that session, from Safari or another app.
COMPUTER is the name given to it in the app, or else the one it gives itself (its host name), in
any case; SESSION is the exact name in the list. Write other letters percent-encoded. A link only
opens: it sends, types and answers nothing. What the app does not know gets a short notice.
