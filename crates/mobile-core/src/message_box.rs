//! A message into Claude's box, only when nothing stands in it: the look and the typing are one
//! command on the host, so that no word typed in between is sent along. Claude can ask something at
//! any moment while it works, and Enter would say yes to that: the box is looked at again before it.

use crate::connection::quote;

/// `held`: a screen printed with its colours in, the words in Claude's message box out. What is only
/// drawn there, dimmed or inverse, are Claude's own hints and its cursor. Ends with 1 without a box,
/// and when a question stands there: that has no `❯` right under the edge, or choices below it.
const HELD: &str = r#"held() { awk '
function solid(s,   o, i, j, p, c, n, a, k) {
  o = ""; d = v = 0
  while (i = index(s, "\033[")) {
    if (!d && !v) o = o substr(s, 1, i - 1)
    s = substr(s, i + 2); j = match(s, /[A-Za-z]/); if (!j) return o
    p = substr(s, 1, j - 1); c = substr(s, j, 1); s = substr(s, j + 1)
    if (c != "m") continue
    if (p == "") p = "0"
    n = split(p, a, ";")
    for (k = 1; k <= n; k++) {
      # The numbers after 38, 48 and 58 are a colour
      if (a[k] == "38" || a[k] == "48" || a[k] == "58") k += (a[k + 1] == "5" ? 2 : 4)
      else if (a[k] == "" || a[k] == "0") d = v = 0
      else if (a[k] == "2") d = 1
      else if (a[k] == "7") v = 1
      else if (a[k] == "22") d = 0
      else if (a[k] == "27") v = 0
    }
  }
  return (d || v) ? o : o s
}
{ line[NR] = $0; bare = $0; gsub(/\033\[[0-9;]*m/, "", bare) }
{ text[NR] = bare }
bare ~ /^──/ { edge[++edges] = NR }
END {
  if (edges < 2 || text[edge[edges - 1] + 1] !~ /^❯/) exit 1
  for (at = edge[edges] + 1; at <= NR; at++) if (text[at] ~ /^ *❯ *[0-9]+\./) exit 1
  for (at = edge[edges - 1] + 1; at < edge[edges]; at++) words = words " " solid(line[at])
  gsub(/ /, " ", words); gsub(/[ \t]+/, " ", words)
  sub(/^ /, "", words); sub(/^❯/, "", words); sub(/^ /, "", words); sub(/ $/, "", words)
  tight = words; gsub(/ /, "", tight)
  if (tight ~ /^Try"/ || tight == "Pressuptoeditqueuedmessages") words = ""
  print words
}'; }"#;

/// What the script said: nothing when it sent the message
#[derive(Debug, PartialEq)]
pub(crate) enum Sent {
    Yes,
    /// Nothing typed: these words stand in the box
    Held(String),
    /// Nothing typed: no box on the screen
    NoBox,
    /// Typed, but no Enter: something else came up on the screen in that moment
    Unsent,
}

/// The message comes on the script's stdin
pub(crate) fn script(target: &str, buffer: &str) -> String {
    let (t, b) = (quote(target), quote(buffer));
    format!(
        "{HELD}\nlook() {{ screen=$(tmux -u capture-pane -p -e -t {t}) && printf '%s\\n' \"$screen\" | held; }}\n\
         tmux has-session -t {t} || exit 1\n\
         words=$(look) || {{ echo @@nobox; exit 0; }}\n\
         [ -z \"$words\" ] || {{ printf '@@held %s\\n' \"$words\"; exit 0; }}\n\
         tmux load-buffer -b {b} - || exit 1\n\
         tmux paste-buffer -p -d -b {b} -t {t} || {{ tmux delete-buffer -b {b}; exit 1; }}\n\
         sleep 0.2\n\
         look > /dev/null || {{ echo @@unsent; exit 0; }}\n\
         tmux send-keys -t {t} Enter"
    )
}

pub(crate) fn said(out: &str) -> Sent {
    for line in out.lines() {
        if line == "@@nobox" {
            return Sent::NoBox;
        }
        if line == "@@unsent" {
            return Sent::Unsent;
        }
        if let Some(words) = line.strip_prefix("@@held ") {
            let short: String = words.chars().take(60).collect();
            return Sent::Held(if short.len() < words.len() { short + "…" } else { short });
        }
    }
    Sent::Yes
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::process::{Command, Stdio};

    /// None: no box
    fn held(screen: &str) -> Option<String> {
        let mut run = Command::new("sh").args(["-c", &format!("{HELD}\nheld")]).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
        run.stdin.take().unwrap().write_all(screen.as_bytes()).unwrap();
        let out = run.wait_with_output().unwrap();
        out.status.success().then(|| String::from_utf8(out.stdout).unwrap().trim_end_matches('\n').to_string())
    }

    #[test]
    fn a_hint_is_no_draft() {
        let screen = |line: &str| format!("● Done.\n\n\u{1b}[38;5;2m──────\u{1b}[0m\n{line}\n\u{1b}[2m──────\u{1b}[0m\n  ? for shortcuts\n");
        for empty in ["❯ ", "❯\u{a0}\u{1b}[7mT\u{1b}[27m\u{1b}[2mry this", "\u{1b}[2m\u{1b}[39m❯ words\u{1b}[0m ", "❯ Try \"fix it\"",
            "❯ Press up to edit queued messages"] {
            assert_eq!(held(&screen(empty)).as_deref(), Some(""), "{empty:?}");
        }
        for (draft, words) in [("❯ half a", "half a"), ("\u{1b}[39m❯\u{a0}\u{1b}[38;5;2mhalf\u{1b}[39m a", "half a"), ("❯ \n  second line", "second line"),
            ("❯ 漢字\n  and more", "漢字 and more")] {
            assert_eq!(held(&screen(draft)).as_deref(), Some(words), "{draft:?}");
        }
        assert_eq!(held("$ ls\n"), None);
    }

    #[test]
    fn a_question_is_no_box() {
        let edge = "─".repeat(20);
        // The two looks of Claude's questions, also under a chat that has an edge of its own
        for above in [String::new(), format!("{edge}\n❯ \n"), format!("{edge}\nwords\n")] {
            assert_eq!(held(&format!("{above}{edge}\n Bash command\n make tea\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n")), None, "{above:?}");
            assert_eq!(held(&format!("{above}{edge}\n Bash command\n make tea\n ❯ 1. Yes\n   2. No\n{edge} orders ─\n")), None, "{above:?}");
        }
        // A list in the box is a message
        assert_eq!(held(&format!("{edge}\n❯ 1. Water\n  2. Sun\n{edge}\n  ? for shortcuts\n")).as_deref(), Some("1. Water 2. Sun"));
    }

    #[test]
    fn says_what_it_found() {
        assert_eq!(said(""), Sent::Yes);
        assert_eq!(said("@@nobox\n"), Sent::NoBox);
        assert_eq!(said("@@unsent\n"), Sent::Unsent);
        assert_eq!(said("@@held half a\n"), Sent::Held("half a".into()));
        assert_eq!(said(&format!("@@held {}\n", "ü".repeat(61))), Sent::Held("ü".repeat(60) + "…"));
    }
}
