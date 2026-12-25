//! A message into Claude's box, only when nothing stands in it: the look and the typing are one
//! command on the host, so that no word typed in between is sent along.

use client_core::tmux::send_text_script;

use crate::connection::quote;

/// `held`: a screen printed with its colours in, the words in Claude's message box out. What is only
/// drawn there, dimmed or inverse, are Claude's own hints and its cursor. Ends with 1 without a box.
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
bare ~ /^──/ { edge[++edges] = NR }
END {
  if (edges < 2) exit 1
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
}

/// The message comes on the script's stdin
pub(crate) fn script(target: &str, buffer: &str) -> String {
    format!(
        "{HELD}\nscreen=$(tmux -u capture-pane -p -e -t {}) || exit 1\n\
         words=$(printf '%s\\n' \"$screen\" | held) || {{ echo @@nobox; exit 0; }}\n\
         [ -z \"$words\" ] || {{ printf '@@held %s\\n' \"$words\"; exit 0; }}\n{}",
        quote(target),
        send_text_script(target, buffer)
    )
}

pub(crate) fn said(out: &str) -> Sent {
    for line in out.lines() {
        if line == "@@nobox" {
            return Sent::NoBox;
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
    fn says_what_it_found() {
        assert_eq!(said(""), Sent::Yes);
        assert_eq!(said("@@nobox\n"), Sent::NoBox);
        assert_eq!(said("@@held half a\n"), Sent::Held("half a".into()));
        assert_eq!(said(&format!("@@held {}\n", "ü".repeat(61))), Sent::Held("ü".repeat(60) + "…"));
    }
}
