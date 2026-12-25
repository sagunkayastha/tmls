//! What programs of the user say about a group of sessions: four small JSON files in a folder on
//! a host. Only read. Each is `{schema: 1, updated, stale_after_min, error, data: {items: []}}`.

use serde_json::Value;

use crate::connection::quote;

/// Ends what is before it. No JSON text has it: control characters are escaped there.
const MARK: char = '\u{1e}';
const LONGEST: usize = 1_000_000;

#[derive(Clone, Debug, Default, PartialEq, uniffi::Record)]
pub struct GroupFiles {
    /// `waiting.json`: what waits for the user
    pub waiting: FileBlock,
    pub running: FileBlock,
    pub failed: FileBlock,
    pub results: FileBlock,
}

#[derive(Clone, Debug, Default, PartialEq, uniffi::Record)]
pub struct FileBlock {
    /// When its program wrote it, as in RFC 3339
    pub updated: Option<String>,
    /// From this age on it is old
    pub old_after_min: Option<u32>,
    /// Why there is nothing, or why what is there may be wrong
    pub problem: Option<String>,
    pub items: Vec<FileItem>,
    /// How many there are in all (`data.total`), when the file holds only the first of them
    pub total: Option<u32>,
}

#[derive(Clone, Debug, Default, PartialEq, uniffi::Record)]
pub struct FileItem {
    pub title: String,
    pub detail: Option<String>,
    /// The project or person it comes from
    pub from: Option<String>,
    /// As in RFC 3339
    pub since: Option<String>,
    /// The tmux session it is about
    pub session: Option<String>,
}

/// The script that prints the files of `folder`, or `None` when that is no usable path
pub(crate) fn read_script(folder: &str) -> Option<String> {
    let path = folder_word(folder.trim().trim_end_matches('/'))?;
    // In the order of GroupFiles' fields
    Some(format!(
        "cd {path} 2>/dev/null || exit 0; for f in waiting running failed results; do \
         head -c {LONGEST} \"$f.json\" 2>/dev/null; printf '\\036'; done"
    ))
}

/// `folder` as one word for the host's shell, or `None` when it is no usable path
pub(crate) fn folder_word(folder: &str) -> Option<String> {
    if folder.is_empty() || folder.chars().any(char::is_control) {
        return None;
    }
    // Quoted, sh would not know what ~ is
    match folder.strip_prefix('~') {
        Some("") => Some("\"$HOME\"".to_string()),
        Some(rest) if rest.starts_with('/') => Some(format!("\"$HOME\"{}", quote(rest))),
        Some(_) => None,
        None => Some(quote(folder)),
    }
}

pub(crate) fn parse(out: &str) -> GroupFiles {
    if out.is_empty() {
        let none = || FileBlock { problem: Some("the folder is not there".into()), ..Default::default() };
        return GroupFiles { waiting: none(), running: none(), failed: none(), results: none() };
    }
    let mut texts = out.split(MARK);
    let mut next = || block(texts.next().unwrap_or_default());
    GroupFiles { waiting: next(), running: next(), failed: next(), results: next() }
}

fn block(text: &str) -> FileBlock {
    let problem = |why: &str| FileBlock { problem: Some(why.into()), ..Default::default() };
    if text.trim().is_empty() {
        return problem("no file");
    }
    let Ok(file) = serde_json::from_str::<Value>(text) else { return problem("the file cannot be read") };
    let (1, Some(items)) = (file["schema"].as_u64().unwrap_or(0), file["data"]["items"].as_array()) else {
        // A list that is only taken for empty would say that all is well
        return FileBlock {
            problem: Some(words(&file["error"]).unwrap_or("the file has a form this app does not know".into())),
            ..Default::default()
        };
    };
    FileBlock {
        updated: words(&file["updated"]),
        old_after_min: file["stale_after_min"].as_u64().and_then(|n| u32::try_from(n).ok()),
        problem: words(&file["error"]),
        items: items.iter().filter_map(item).collect(),
        total: file["data"]["total"].as_u64().and_then(|n| u32::try_from(n).ok()),
    }
}

fn item(item: &Value) -> Option<FileItem> {
    Some(FileItem {
        title: words(&item["title"])?,
        detail: words(&item["detail"]),
        from: words(&item["from"]),
        since: words(&item["since"]),
        session: words(&item["session"]),
    })
}

fn words(value: &Value) -> Option<String> {
    value.as_str().map(str::trim).filter(|s| !s.is_empty()).map(str::to_string)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_folder_is_a_path_and_nothing_else() {
        let script = |folder| read_script(folder).unwrap_or_default();
        assert!(script("~/my day/").starts_with("cd \"$HOME\"'/my day' 2>"));
        assert!(script("/data/$(reboot)").starts_with("cd '/data/$(reboot)' 2>"));
        for bad in ["", "  ", "~other/x", "a\nb"] {
            assert_eq!(read_script(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn reads_what_is_there_and_says_what_is_not() {
        let waiting = r#"{"schema": 1, "updated": "2026-01-02T03:04:05-07:00", "stale_after_min": 75, "error": null, "data": {"items": [
            {"title": "Pick a date format", "detail": null, "from": "web-shop", "since": "2026-01-02T01:00:00-07:00", "session": "web-shop"},
            {"detail": "no title"}, 7], "total": 12}}"#;
        let running = r#"{"schema": 1, "error": "half of it", "data": {"items": [{"title": "copy"}]}}"#;
        let files = parse(&format!("{waiting}{MARK}{running}{MARK}{{\"schema\": 1, \"da{MARK}{MARK}"));
        assert_eq!(files.waiting.updated.as_deref(), Some("2026-01-02T03:04:05-07:00"));
        assert_eq!((files.waiting.old_after_min, &files.waiting.problem), (Some(75), &None));
        assert_eq!(files.waiting.items, [FileItem {
            title: "Pick a date format".into(), detail: None, from: Some("web-shop".into()),
            since: Some("2026-01-02T01:00:00-07:00".into()), session: Some("web-shop".into()),
        }]);
        assert_eq!((files.waiting.total, files.running.total), (Some(12), None));
        assert_eq!((files.running.items.len(), files.running.problem.as_deref()), (1, Some("half of it")));
        assert_eq!(files.failed.problem.as_deref(), Some("the file cannot be read"));
        assert_eq!(files.results.problem.as_deref(), Some("no file"));
        assert_eq!(parse("").waiting.problem.as_deref(), Some("the folder is not there"));
    }

    #[test]
    fn another_form_is_not_taken_for_an_empty_list() {
        for text in [r#"{"schema": 2, "data": {"items": []}}"#, r#"{"schema": 1, "data": {"items": "none"}}"#, r#"{"schema": 1}"#] {
            assert_eq!(block(text).problem.as_deref(), Some("the file has a form this app does not know"), "{text}");
        }
        assert_eq!(block(r#"{"schema": 1, "error": "no disk", "data": null}"#).problem.as_deref(), Some("no disk"));
        assert_eq!(block(r#"{"schema": 1, "data": {"items": []}}"#), FileBlock::default());
    }
}
