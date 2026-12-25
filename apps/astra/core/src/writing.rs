//! What Claude is writing right now, from its screen: the conversation's file gets a reply only
//! when it is complete.

/// The reply in `block`, the lines of the screen from the last ● on, as Markdown with its lines
/// put together again. Empty when the block is something else, such as a tool.
pub(crate) fn reply(block: &str) -> String {
    let mut lines = block.lines().map(str::trim_end);
    let Some(first) = lines.next().and_then(|line| line.strip_prefix(['●', '⏺'])) else { return String::new() };
    let first = first.trim();
    let mut lines: Vec<&str> = std::iter::once(first).chain(lines.map(|line| line.strip_prefix("  ").unwrap_or(line))).collect();
    while lines.last().is_some_and(|line| line.is_empty()) {
        lines.pop();
    }
    // `Bash(make test)`, `server - tool (MCP)(…)`, `Reading 3 files… (ctrl+o to expand)`
    let name = first.split('(').next().unwrap_or("");
    let called = first.contains("(MCP)(") || (first.contains('(') && !name.is_empty() && !name.contains(' '));
    if first.is_empty() || called || lines.iter().any(|line| line.contains("(ctrl+") || line.trim_start().starts_with('⎿')) {
        return String::new();
    }
    let width = lines.iter().map(|line| line.chars().count()).max().unwrap_or(0);
    let mut text = String::new();
    let mut before = "";
    for line in lines {
        let word = line.split_whitespace().next().unwrap_or("");
        // Claude breaks a line only where the next word has no room
        let broken = !before.is_empty() && !word.is_empty() && !starts_something(word)
            && before.chars().count() + 1 + word.chars().count() > width;
        if broken {
            text.push(' ');
            text.push_str(line.trim_start());
        } else {
            if !text.is_empty() {
                text.push('\n');
            }
            text.push_str(line);
        }
        before = line;
    }
    text
}

/// A point of a list, or a table's line
fn starts_something(word: &str) -> bool {
    let number = word.strip_suffix(['.', ')']).is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()));
    number || matches!(word, "-" | "*" | "+" | "•") || word.starts_with(['│', '├', '└', '┌', '|'])
}

/// Whether `writing`, from the screen, is the beginning of `reply`, from the conversation's file
#[uniffi::export]
pub fn same_reply(reply: String, writing: String) -> bool {
    const ENOUGH: usize = 40;
    // The screen has no Markdown marks and no addresses of links
    let mut plain = String::new();
    let mut rest = reply.as_str();
    while let Some((before, after)) = rest.split_once("](") {
        plain.push_str(before);
        rest = after.split_once(')').map_or("", |(_, rest)| rest);
    }
    plain.push_str(rest);
    let letters = |text: &str| text.chars().filter(|c| c.is_alphanumeric()).take(ENOUGH).collect::<String>();
    let (plain, writing) = (letters(&plain), letters(&writing));
    !writing.is_empty() && plain.starts_with(&writing)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lines_come_together_again() {
        let block = "● The garden plan has three parts and each of them needs\n  its own bed. Water comes first.\n\n  - Beans next to the old\n    fence, as they need something to climb on in the summer\n  - Peas\n  1. Dig\n";
        assert_eq!(reply(block), "The garden plan has three parts and each of them needs its own bed. Water comes first.\n\n- Beans next to the old\n  fence, as they need something to climb on in the summer\n- Peas\n1. Dig");
        assert_eq!(reply("⏺ One\n"), "One");
        assert_eq!(reply("● Short (as it should be), yes"), "Short (as it should be), yes");
    }

    #[test]
    fn other_blocks_are_no_reply() {
        for block in ["● Bash(make test)\n  ⎿  12 passed", "● Reading 3 files… (ctrl+o to expand)", "● shop - find (MCP)(name: \"tea\")",
                      "● Update(\n  a.txt)", "● Done here\n  ⎿  12 passed", "✻ Thinking…", "", "●"] {
            assert_eq!(reply(block), "", "{block}");
        }
    }

    #[test]
    fn a_reply_is_known_by_its_beginning() {
        let same = |reply: &str, writing: &str| same_reply(reply.into(), writing.into());
        assert!(same("All **12 tests** pass, see [the log](https://example.org/a).", "All 12 tests pass, see the lo"));
        assert!(!same("All 12 tests pass.", "All 13 tests"));
        assert!(!same("All 12", "All 12 tests pass"));
        assert!(!same("All", ""));
    }
}
