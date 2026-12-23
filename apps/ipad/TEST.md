# Test list for a real iPad

Before: a host with sshd and tmux, a session (`tmux new -s test`), and the host's fingerprint:
`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`.

## Install
- [ ] The tool signs and installs `tmls.ipa` over the cable
- [ ] Developer Mode is on (Settings > Privacy & Security), the account is trusted (Settings > General > VPN & Device Management)
- [ ] The app opens and shows a public key. A red Keychain error instead: note its number

## Attach
- [ ] Put the public key into `~/.ssh/authorized_keys` of the user on the host (Copy or Share)
- [ ] Fill in host, port, user and session, tap Attach. iPadOS asks about the local network: Allow, then Try again
- [ ] "New host" shows the same fingerprint as the host. Trust: the session appears
- [ ] Again over the VPN, if you use one (its address is a new host: it asks again)

## Drawing, in a Claude Code session
- [ ] Colours, box lines without gaps, wide characters (漢字) and status symbols line up
- [ ] Long output scrolls without leftovers

## Keys
- [ ] Screen keyboard: esc, ctrl then C, tab, the four arrows in the row above it
- [ ] Hardware keyboard: Esc, Ctrl+C, Tab, arrows, Shift+Tab, Option+Enter

## Size
- [ ] Turn the iPad both ways: tmux fills the screen each time
- [ ] Hide and show the keyboard; change the window size if you use windows

## Return
- [ ] Leave the app for 10 minutes, come back: the last screen is there, then it attaches by itself
- [ ] Lock the iPad for a minute, unlock: same
- [ ] Turn Wi-Fi off and on: "Reconnecting", then attached

## Safety and update
- [ ] Log (top right) shows steps, no host, user or key
- [ ] Install the same `.ipa` again: the public key is still the same one

When something fails: Log > Copy, a screenshot, and which line of this list.
