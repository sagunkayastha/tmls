# Test list for a real iPad

Before: a host with sshd and tmux, and the host's fingerprint:
`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`.

Answers, messages and Stop are real: test them only in a session made for the test, never in one with
work in it. For example, in an empty folder: `tmux new -s test`, then `claude` in it. Accept Claude's
question about the folder in the terminal first.

## Install
- [ ] The tool signs and installs `tmls.ipa` over the app that is there
- [ ] Settings (gear, or Cmd+,) > About shows the build number of this `.ipa`
- [ ] After an update: the public key is still the same, the hosts are still there, no question about a known host's key

## New session
- [ ] The + over the session list, or Cmd+N: computer, folder (recent and trusted first), agent, name, first message; it opens by itself
- [ ] A folder Claude does not trust yet: the form says so, and Claude's question stands in the terminal, unanswered. After the answer the first message goes out
- [ ] Long press on a session > End Session… asks first; a main session or one named after it wants its name typed

## Settings
- [ ] Look: a tap on a theme changes the whole app at once; light, dark or the iPad's own; accent colour
- [ ] Look: both sliders change the sample and the chat, code and terminal behind it; the chat stays where it was
- [ ] Chat: Return sends or makes a new line (real keyboard), tool steps, open at the last line
- [ ] Machines: status of each, "Test the connection", the public key
- [ ] About: build number, valid until, "Report a problem" opens the session chosen there
- [ ] All of it is the same after a new start

## Hosts
- [ ] First install only: the public key goes into `~/.ssh/authorized_keys` on the host; iPadOS asks about the local network: Allow
- [ ] A new host: "New host" shows the same fingerprint as the host. Trust: its sessions appear
- [ ] Two new hosts: the second question comes after the first is answered
- [ ] A host that is switched off: a grey row with the reason, the other hosts go on

## List
- [ ] The sessions of all hosts, waiting ones first; only "waits for you" is orange
- [ ] A session that starts to wait, or ends its turn, moves within about 5 seconds
- [ ] Touch and hold a session: Open in New Window

## Words in the box
- [ ] Type half a sentence in a Claude session's terminal, then send a message from its chat: nothing is typed, the app says what stands there and offers the terminal; after it is cleared, "Send now" sends

## Tables in a chat
- [ ] A long table of three columns: no text over another, none cut off, the whole width used; the same with the largest text, flat and upright
- [ ] A table of many columns: whole words; pushed to the side only when they have no room beside each other

## Start and overview
- [ ] Settings > Start: main session, and for each half a name, its sessions and a folder. After the next start the app is in the main session's chat; a keyboard writes there without a tap
- [ ] Sliding to the right opens the list, sliding to the left the files. Both follow the finger; sideways they stand beside the chat, which can still be used, and a tap on it closes nothing; upright they lie over it and a tap beside them closes them. Code and tables that are too wide still scroll sideways
- [ ] The main session's name and "Overview" with its count are at the top of every page, also upright; Cmd-1 and Cmd-2 open them, Cmd-0 changes between the two, Cmd-[ and Cmd-] open the list and the files; all are in the list that comes while Cmd is held
- [ ] Overview: the name of a half opens its main session. A tap on a line offers "Talk to" that session, with the line in the message box and not sent, and "Talk to agent" while its session runs
- [ ] The list has Main (the two halves' main sessions), All and Waiting with its number; it starts with Main. Overview has a switch to the Board: a card for each session, the same three tabs, the oldest question large on top; the next start has the last one
- [ ] Files: what the chat made or named, newest first, nothing else. A picture, a Markdown page, code and a PDF open in the panel; full screen; Share; a file name in a reply opens it. A large file waits for a tap
- [ ] The two halves have the same size, side by side or, upright, one above the other; at most three lines in a part, the others behind "more"
- [ ] A line about a session opens it. A part that is old, or has no file, says so
- [ ] While the chat is open the button to the overview shows how much waits, and nothing moves by itself
- [ ] Settings > Machines > a host > Second address: with Wi-Fi off, or away from home, the host still connects
- [ ] A message written while the host is away waits, is still there after the app was closed, and goes out once
- [ ] A host that was saved before this build is still there after the update

## Looks
- [ ] The button with two squares in the bar over the session list, or Settings > Look > Sessions: "List and chat" and "One question at a time". The next start has the last one
- [ ] Back in "List and chat": the same session, the same place, the text in the message box still there
- [ ] One question at a time: the whole command stands on the card. After an answer the next card comes, and takes a tap only after a moment
- [ ] Later puts the card at the end; Open session opens its chat; the tiles under the card unfold

## Chat (Claude sessions)
- [ ] While a long answer is written the newest line stays in sight above the message box; after scrolling up the chat stays where you are
- [ ] After Reject the step says "1 rejected", not "1 failed"
- [ ] The chat opens at its end; scrolling up in a long one is smooth
- [ ] Bold text, code, tables and links are drawn; "Read 4 files, ran 1 command" unfolds
- [ ] Scroll up, open another session, come back: the same place. Text in the message box is still there
- [ ] Send a message to the test session: it appears in the chat, once
- [ ] Send one while Claude works: it waits, and goes out after the turn
- [ ] While Claude writes, its text appears bit by bit; when it is done it stays in place, once, now with its formatting
- [ ] Scroll up while Claude writes: the page stays where you are
- [ ] Stop ends the turn

## Questions (test session only)
- [ ] Ask Claude to run a harmless command that needs a yes: the card shows the whole command
- [ ] Reject: Claude stops. Ask again, Approve: the command runs, once
- [ ] Let it ask, answer it in the terminal on the computer: the card goes away
- [ ] A question with several options to pick from: no Approve, only "Open terminal"
- [ ] With another session waiting: "Next" in the bar opens it

## Terminal
- [ ] Chat to terminal and back, with the switch in the bar
- [ ] Colours, box lines without gaps, wide characters (漢字) and status symbols line up
- [ ] Screen keyboard: esc, ctrl then C, tab, the four arrows in the row above it
- [ ] Hardware keyboard: Esc, Ctrl+C, Tab, arrows, Shift+Tab, Option+Enter
- [ ] Turn the iPad both ways, show and hide the keyboard, change the window's size: tmux fills the screen

## Keyboard
- [ ] Cmd-J next question, Cmd-T chat or terminal, Cmd-R refresh
- [ ] In the message box: Return sends, Shift-Return makes a new line

## Return
- [ ] Leave the app for 10 minutes, come back: the list and an open terminal connect by themselves
- [ ] Lock the iPad for a minute, unlock: same
- [ ] Turn Wi-Fi off and on: same

## Safety
- [ ] Settings > About > Log shows steps, no host, user or key

When something fails: Settings > About > Log > Copy, a screenshot, the build number, and which line of this list.
