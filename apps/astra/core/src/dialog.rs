//! Claude's permission dialog, read strictly off a screen: the app shows an Approve button only
//! for a [`Dialog`], so anything this reader is not sure about is [`Asking::Unclear`] and gets
//! answered in the terminal.
//!
//! Sure means: the dialog is the last thing on the screen, its start is on the screen too, nothing
//! in it is folded away, and its choices are numbered, from "1. Yes" to one that says No.

/// One of the numbered answers
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Choice {
    pub number: u32,
    pub label: String,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Dialog {
    /// "Do you want to proceed?"
    pub question: String,
    /// What it is about ("Bash command"), then everything else above the question: the whole
    /// command or change, as it stands on the screen
    pub title: String,
    pub lines: Vec<String>,
    /// The first is Yes, the last is No
    pub choices: Vec<Choice>,
}

/// What a Claude screen asks
#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum Asking {
    Nothing,
    Permission { dialog: Dialog },
    /// Something waits for an answer that this app does not read for sure: use the terminal
    Unclear,
}

/// "Esc to cancel · Tab to amend", or " tab to amend · esc to cancel". Where Enter picks something
/// it is another kind of question.
fn is_footer(line: &str) -> bool {
    let line = line.trim().to_lowercase();
    let mut parts = line.split(" · ");
    parts.clone().any(|part| part == "esc to cancel") && !parts.any(|part| part.contains("enter "))
}

/// The dialog's lower edge, with the session's name in it: "──────── name ─"
fn is_named_rule(line: &str) -> bool {
    is_rule(line) && line.ends_with('─') && line.contains(' ')
}

/// `❯ 2. Label`: whether it is marked, its number, its label
fn choice(line: &str) -> Option<(bool, Choice)> {
    let line = line.trim();
    let (marked, line) = match line.strip_prefix('❯') {
        Some(rest) => (true, rest.trim_start()),
        None => (false, line),
    };
    let (number, label) = line.split_once(". ")?;
    if number.is_empty() || number.len() > 2 || !number.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some((marked, Choice { number: number.parse().ok()?, label: label.trim().to_string() }))
}

fn is_rule(line: &str) -> bool {
    line.starts_with("──")
}

fn is_dashes(line: &str) -> bool {
    let line = line.trim();
    !line.is_empty() && line.chars().all(|c| c == '╌')
}

/// A line that stands for others: "… +12 lines", "… 3 more lines", "↑ 54 more lines"
fn is_fold(line: &str) -> bool {
    let line = line.trim_start().trim_start_matches(['+', '-', '│', ' ']);
    (line.starts_with(['…', '↑', '↓']) || line.starts_with("...")) && line.contains("line")
}

/// The dialog at the end of `screen`, if every part of it is as expected
pub(crate) fn permission(screen: &str) -> Option<Dialog> {
    let lines: Vec<&str> = screen.lines().map(str::trim_end).collect();
    let mut end = lines.iter().rposition(|line| !line.is_empty())?;
    if is_named_rule(lines[end]) {
        end = end.checked_sub(1)?;
    }
    if !is_footer(lines[end]) {
        return None;
    }
    // Upwards from the footer: the choices, some of which may go over several lines
    let mut choices: Vec<Choice> = Vec::new();
    let mut marks = 0;
    let mut wrapped: Vec<&str> = Vec::new();
    loop {
        end = end.checked_sub(1)?;
        let line = lines[end];
        if is_fold(line) {
            return None;
        }
        if let Some((marked, mut found)) = choice(line) {
            for more in wrapped.drain(..).rev() {
                found.label.push(' ');
                found.label.push_str(more);
            }
            marks += usize::from(marked);
            let first = found.number == 1;
            choices.insert(0, found);
            if first {
                break;
            }
        } else if line.is_empty() {
            if !wrapped.is_empty() {
                return None;
            }
        } else if wrapped.len() < 3 && !is_rule(line) {
            wrapped.push(line.trim());
        } else {
            return None;
        }
    }
    let rising = choices.windows(2).all(|pair| pair[0].number < pair[1].number);
    let (yes, no) = (choices.first()?, choices.last()?);
    let says_no = no.label == "No" || no.label.starts_with("No,");
    if marks != 1 || !rising || yes.label != "Yes" || !says_no {
        return None;
    }

    let ask = lines[..end].iter().rposition(|line| !line.is_empty())?;
    let question = lines[ask].trim();
    if !(question.starts_with("Do you want to ") && question.ends_with('?')) {
        return None;
    }
    // Without its upper edge on the screen, part of the dialog may be out of sight
    let top = lines[..ask].iter().rposition(|line| is_rule(line))? + 1;
    let body = &lines[top..ask];
    if body.iter().any(|line| is_fold(line)) {
        return None;
    }
    // Between the dashes stands the command or the change, where every line counts. Above them
    // Claude may give a tip about itself.
    let dashes = body.iter().position(|line| is_dashes(line)).unwrap_or(0);
    let mut shown = body
        .iter()
        .enumerate()
        .filter(|(i, line)| {
            let tip = *i < dashes && line.trim().starts_with("Tip: ");
            !(tip || line.is_empty() || is_dashes(line))
        })
        .map(|(_, line)| line.strip_prefix(' ').unwrap_or(line).to_string());
    let title = shown.next()?.trim().to_string();
    let lines: Vec<String> = shown.collect();
    if lines.is_empty() {
        return None;
    }
    Some(Dialog { question: question.to_string(), title, lines, choices })
}

#[cfg(test)]
mod tests {
    use super::*;

    const COMMAND: &str = "\
● I will build it first.
──────────────────────────────────────────
 Bash command
 Tip: something about modes
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
 make build && \\
   make check
 Tip: not a tip but part of the command
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and don't ask again for make
      commands in this folder
   3. No, and tell Claude what to do differently

 Esc to cancel · Tab to amend


";

    #[test]
    fn a_command_is_read_whole() {
        let dialog = permission(COMMAND).unwrap();
        assert_eq!(dialog.question, "Do you want to proceed?");
        assert_eq!(dialog.title, "Bash command");
        assert_eq!(dialog.lines, ["make build && \\", "  make check", "Tip: not a tip but part of the command"]);
        let labels: Vec<_> = dialog.choices.iter().map(|c| (c.number, c.label.as_str())).collect();
        assert_eq!(labels, [
            (1, "Yes"),
            (2, "Yes, and don't ask again for make commands in this folder"),
            (3, "No, and tell Claude what to do differently"),
        ]);
    }

    /// As Claude Code 2.1.358 draws it
    const NAMED: &str = "\
● Bash(echo \"alpha beta\" >> notes.txt)
  ⎿ \u{a0}Waiting…

──────────────────────────────────────────
 Bash command
 Append a line to notes.txt

╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
 echo \"alpha beta\" >> notes.txt
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and always allow access to garden from this project
   3. Yes, and switch to auto mode · auto mode handles these prompts for you
   4. No

 tab to amend · esc to cancel
──────────────────────────────── garden ─
";

    #[test]
    fn the_edge_may_be_under_it_with_a_name() {
        let dialog = permission(NAMED).unwrap();
        assert_eq!(dialog.title, "Bash command");
        assert_eq!(dialog.lines, ["Append a line to notes.txt", "echo \"alpha beta\" >> notes.txt"]);
        assert_eq!(dialog.choices.iter().map(|c| c.number).collect::<Vec<_>>(), [1, 2, 3, 4]);

        // A long command has bars, and a warning under it: both are shown
        let long = NAMED.replace(" echo \"alpha", " │ for i in 1 2; do\n │   echo \"alpha");
        let warned = long.replace("╌\n\n Do you", "╌\n A nested command can't be checked\n\n Do you");
        assert_eq!(permission(&warned).unwrap().lines, [
            "Append a line to notes.txt", "│ for i in 1 2; do", "│   echo \"alpha beta\" >> notes.txt",
            "A nested command can't be checked",
        ]);
        for (what, from, to) in [
            ("folded behind the bars", " │ for i in 1 2; do", " │ … +4 lines"),
            ("too long for the screen", "4. No\n\n", "4. No\n ↑ 54 more lines\n"),
            ("too long, and a reason after No", "4. No\n\n", "4. No, and say why\n ↑ 54 more lines\n"),
            ("the input box is under it", "garden ─\n", "garden ─\n❯ \n──────────\n"),
            ("two edges", "garden ─\n", "garden ─\n──────── garden ─\n"),
            ("Enter picks", "tab to amend", "enter to select"),
            ("no way out", " · esc to cancel", ""),
        ] {
            let screen = long.replace(from, to);
            assert_ne!(screen, long, "{what}");
            assert!(permission(&screen).is_none(), "{what}");
        }
    }

    #[test]
    fn a_file_change_is_read_too() {
        let screen = COMMAND.replace("proceed?", "make this edit to poem.txt?").replace("Bash command", "Edit file");
        assert_eq!(permission(&screen).unwrap().question, "Do you want to make this edit to poem.txt?");
    }

    #[test]
    fn what_is_not_sure_is_no_dialog() {
        assert!(permission("").is_none());
        for (what, from, to) in [
            ("quoted in a reply, the input box is under it", "Tab to amend", "Tab to amend\n❯ "),
            ("another question", "Do you want to proceed?", "Which colour?"),
            ("its start is off the screen", "──────────────────────────────────────────\n", ""),
            ("a part is folded away", "   make check", "   … +12 lines"),
            ("Yes is not the first", "1. Yes", "1. Yes, always"),
            ("no way to say no", "3. No, and tell", "3. Tell"),
            ("nothing marked", "❯", " "),
            ("numbers out of order", "3. No", "2. No"),
            ("no numbers", "1. ", ""),
            ("another footer", "Esc to cancel", "Enter to confirm · Esc to cancel"),
        ] {
            let screen = COMMAND.replace(from, to);
            assert_ne!(screen, COMMAND, "{what}");
            assert!(permission(&screen).is_none(), "{what}");
        }
    }

    #[test]
    fn a_dialog_without_content_is_not_sure() {
        let screen = "────\n Bash command\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Esc to cancel\n";
        assert!(permission(screen).is_none());
    }

    #[test]
    fn the_mark_may_move_without_a_change() {
        let moved = COMMAND.replace("❯ 1.", "  1.").replace("  2.", "❯ 2.");
        assert_eq!(permission(&moved), permission(COMMAND));
    }
}
