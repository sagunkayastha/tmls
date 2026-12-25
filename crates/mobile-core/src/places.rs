//! What a new session needs to know of its host: the folders worked in, whether Claude trusts
//! them, and the agents tmls can start there. The rules are tmls's (`create.py`).

use client_core::tmux;
use serde::de::{Deserializer, MapAccess, Visitor};
use serde_json::Value;

use crate::connection::quote;
use crate::home::folder_word;

/// Newest prompts first; more is no help in choosing
const RECENT: usize = 15;
const MOST_FOLDERS: usize = 60;

/// A folder of the host, under its home written with `~`
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Place {
    pub path: String,
    /// Claude starts there without its question whether to trust the folder; `None`: not known
    pub trusted: Option<bool>,
}

/// Something a new session can start
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Starter {
    pub name: String,
    /// Empty: only a shell
    pub command: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Places {
    /// Folders of the newest prompts and of open sessions, then the others that are trusted
    pub folders: Vec<Place>,
    /// The host's own presets first, as they stand in its file
    pub starters: Vec<Starter>,
}

/// Home, presets, folders of open sessions, folders of the newest prompts, and the trusted ones
/// after "known"; NUL between them
pub(crate) const PLACES: &str = r#"printf '%s\0' "$HOME"
cat "$HOME/.config/tmls/agent-presets.json" 2>/dev/null; printf '\0'
tmux list-panes -a -F '#{pane_current_path}' 2>/dev/null; printf '\0'
tail -n 2000 "$HOME/.claude/history.jsonl" 2>/dev/null | grep -o '"project": *"[^"]*"'; printf '\0'
python3 -c 'import json, os
projects = json.load(open(os.path.expanduser("~/.claude.json"))).get("projects", {})
print("known")
for path, project in projects.items():
    if project.get("hasTrustDialogAccepted") and "\n" not in path and os.path.isdir(path): print(path)' 2>/dev/null
exit 0"#;

pub(crate) fn places(out: &str) -> Places {
    let mut parts = out.split('\0');
    let mut next = || parts.next().unwrap_or("");
    let (home, presets, panes, projects, trusted) = (next(), next(), next(), next(), next());
    let home = home.trim_end_matches('/');
    let trusted: Option<Vec<&str>> = trusted.strip_prefix("known\n").map(|paths| paths.lines().collect());
    let projects = projects.lines().rev().filter_map(|line| {
        serde_json::from_str::<Value>(&format!("{{{line}}}")).ok()?["project"].as_str().map(str::to_string)
    });
    let mut paths: Vec<String> = Vec::new();
    let mut add = |path: String, most: usize| {
        let path = if path.len() > 1 { path.trim_end_matches('/').to_string() } else { path };
        let usable = path.starts_with('/') && path != home && !path.chars().any(char::is_control);
        if usable && paths.len() < most && !paths.contains(&path) {
            paths.push(path);
        }
    };
    projects.chain(panes.lines().map(str::to_string)).for_each(|path| add(path, RECENT));
    let mut others = trusted.clone().unwrap_or_default();
    others.sort_unstable();
    others.into_iter().for_each(|path| add(path.to_string(), MOST_FOLDERS));
    paths.insert(0, home.to_string());
    let folders = paths.iter().filter(|path| !path.is_empty()).map(|path| Place {
        path: short(path, home),
        // Claude asks about a folder unless it or one above it was accepted
        trusted: trusted.as_ref().map(|trusted| trusted.iter().any(|t| within(path, t))),
    });
    Places { folders: folders.collect(), starters: starters(presets) }
}

fn within(path: &str, above: &str) -> bool {
    path.strip_prefix(above.trim_end_matches('/')).is_some_and(|rest| rest.is_empty() || rest.starts_with('/'))
}

fn short(path: &str, home: &str) -> String {
    if !home.is_empty() && within(path, home) { format!("~{}", &path[home.len()..]) } else { path.to_string() }
}

fn starters(presets: &str) -> Vec<Starter> {
    let mut all: Vec<Starter> = entries(presets).into_iter().filter_map(|(name, argv)| {
        let command = argv.as_array()?.iter().map(|word| word.as_str().filter(|w| !w.is_empty()).map(str::to_string));
        let command: Vec<String> = command.collect::<Option<_>>()?;
        (!name.is_empty() && !command.is_empty()).then_some(Starter { name, command })
    }).collect();
    for name in ["claude", "codex", "opencode"] {
        if !all.iter().any(|one| one.name == name) {
            all.push(Starter { name: name.into(), command: vec![name.into()] });
        }
    }
    all.push(Starter { name: "shell".into(), command: Vec::new() });
    all
}

/// The entries of a JSON object in the file's order: the first preset is the usual one
fn entries(text: &str) -> Vec<(String, Value)> {
    struct Entries;
    impl<'de> Visitor<'de> for Entries {
        type Value = Vec<(String, Value)>;
        fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
            f.write_str("a JSON object")
        }
        fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Self::Value, A::Error> {
            let mut entries = Vec::new();
            while let Some(entry) = map.next_entry()? {
                entries.push(entry);
            }
            Ok(entries)
        }
    }
    serde_json::Deserializer::from_str(text).deserialize_map(Entries).unwrap_or_default()
}

/// Prints the folders in `folder`, NUL after each; hidden ones are left out
pub(crate) fn inside_script(folder: &str) -> Option<String> {
    Some(format!(r#"cd -- {} 2>/dev/null || exit 3; for d in */; do [ -d "$d" ] && printf '%s\0' "${{d%/}}"; done; exit 0"#, folder_word(folder)?))
}

pub(crate) fn inside(out: &str) -> Vec<String> {
    let mut names: Vec<String> =
        out.split('\0').filter(|name| !name.is_empty() && !name.chars().any(char::is_control)).map(str::to_string).collect();
    names.sort_by_key(|name| name.to_lowercase());
    names
}

/// The name a session gets by itself, as tmux can take it
pub(crate) fn usable(name: &str) -> String {
    let name: String = name.trim().chars().map(|c| if ":.#".contains(c) || c.is_control() { '-' } else { c }).collect();
    let name: String = name.trim_start_matches('-').chars().take(tmux::MAX_NAME_CHARS - 4).collect();
    if name.is_empty() { "session".into() } else { name }
}

/// Whether a folder is something the host can look up
pub(crate) fn is_folder(folder: &str) -> bool {
    folder_word(folder).is_some() && quote(folder).len() < 4096
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recent_folders_come_first_and_the_trusted_ones_are_marked() {
        let out = "/people/me\0{\"yolo\": [\"claude\", \"--fast\"], \"bad\": [1], \"codex\": [\"codex\", \"-x\"]}\0/srv/shop\n/people/me\n/people/me/\n\0\
                   \"project\":\"/people/me/a\"\n\"project\": \"/people/me/b c\"\nnoise\n\"project\":\"/people/me/a\"\n\0known\n/srv\n/people/me/a\n/people/me/old\n";
        let found = places(out);
        let folders: Vec<_> = found.folders.iter().map(|f| (f.path.as_str(), f.trusted)).collect();
        assert_eq!(folders, [("~", Some(false)), ("~/a", Some(true)), ("~/b c", Some(false)), ("/srv/shop", Some(true)),
            ("~/old", Some(true)), ("/srv", Some(true))]);
        let names: Vec<_> = found.starters.iter().map(|s| s.name.as_str()).collect();
        assert_eq!(names, ["yolo", "codex", "claude", "opencode", "shell"]);
        assert_eq!(found.starters[1].command, ["codex", "-x"]);
    }

    #[test]
    fn without_python_trust_is_not_known() {
        let found = places("/root\0\0\0\0");
        assert_eq!(found.folders, [Place { path: "~".into(), trusted: None }]);
        assert_eq!(found.starters.len(), 4);
    }

    #[test]
    fn a_name_is_made_usable() {
        for (name, good) in [("my.repo", "my-repo"), ("--x", "x"), ("", "session"), ("a:b#c", "a-b-c")] {
            assert_eq!(usable(name), good);
            assert_eq!(tmux::valid_session_name(good), Ok(()));
        }
    }
}
