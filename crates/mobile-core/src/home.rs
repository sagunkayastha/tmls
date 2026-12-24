//! The user's day: a few small JSON files in a folder on a host, written by programs of the user.
//! Only read. Each file is `{schema, updated, stale_after_min, error, data}`. Two are known by
//! their name; the one about the machine itself has a name of its own on each host, and is known
//! by its `timers`.

use serde_json::Value;

use crate::connection::quote;

/// Ends what is before it. No JSON text has it: control characters are escaped there.
const MARK: char = '\u{1e}';
const LONGEST: usize = 1_000_000;

#[derive(Clone, Debug, Default, PartialEq, uniffi::Record)]
pub struct Home {
    /// `needs.json`: what others need from the user
    pub needs: HomeBlock,
    /// The file with `timers`: services that are down and timers that failed
    pub failed: HomeBlock,
    /// `night.json`: what the jobs of the night brought
    pub results: HomeBlock,
}

#[derive(Clone, Debug, Default, PartialEq, uniffi::Record)]
pub struct HomeBlock {
    /// When its program wrote it, as in RFC 3339
    pub updated: Option<String>,
    /// From this age on it is old
    pub old_after_min: Option<u32>,
    /// Why there is nothing, or why what is there may be wrong
    pub problem: Option<String>,
    pub items: Vec<HomeItem>,
}

#[derive(Clone, Debug, Default, PartialEq, uniffi::Record)]
pub struct HomeItem {
    pub title: String,
    pub detail: Option<String>,
    /// The day it is due, `YYYY-MM-DD`
    pub due: Option<String>,
    /// Who asks, or how a job ended
    pub label: Option<String>,
}

/// The script that prints the files of `folder`, or `None` when that is no usable path
pub(crate) fn read_script(folder: &str) -> Option<String> {
    let folder = folder.trim().trim_end_matches('/');
    if folder.is_empty() || folder.chars().any(char::is_control) {
        return None;
    }
    // Quoted, sh would not know what ~ is
    let path = match folder.strip_prefix('~') {
        Some("") => "\"$HOME\"".to_string(),
        Some(rest) if rest.starts_with('/') => format!("\"$HOME\"{}", quote(rest)),
        Some(_) => return None,
        None => quote(folder),
    };
    // In the order of Home's fields
    Some(format!(
        "cd {path} 2>/dev/null || exit 0; one() {{ [ -f \"$1\" ] && head -c {LONGEST} \"$1\"; printf '\\036'; }}; \
         one needs.json; one \"$(grep -l '\"timers\"' ./*.json 2>/dev/null | head -n 1)\"; one night.json"
    ))
}

pub(crate) fn parse(out: &str) -> Home {
    let mut texts = out.split(MARK);
    let mut next = |file: &str, items: fn(&Value) -> Vec<HomeItem>| block(file, texts.next().unwrap_or_default(), items);
    Home {
        needs: next("needs.json", needs),
        failed: next("A file with timers", failed),
        results: next("night.json", results),
    }
}

fn block(file: &str, text: &str, items: fn(&Value) -> Vec<HomeItem>) -> HomeBlock {
    let problem = |why: &str| HomeBlock { problem: Some(format!("{file} {why}")), ..Default::default() };
    if text.trim().is_empty() {
        return problem("is not in the folder");
    }
    let Ok(file) = serde_json::from_str::<Value>(text) else { return problem("cannot be read") };
    if file["schema"] != 1 {
        return problem("has a form this app does not know");
    }
    HomeBlock {
        updated: words(&file["updated"]),
        old_after_min: file["stale_after_min"].as_u64().and_then(|n| u32::try_from(n).ok()),
        problem: words(&file["error"]),
        items: items(&file["data"]),
    }
}

fn words(value: &Value) -> Option<String> {
    value.as_str().map(str::trim).filter(|s| !s.is_empty()).map(str::to_string)
}

fn list(value: &Value) -> impl Iterator<Item = &Value> {
    value.as_array().into_iter().flatten()
}

fn needs(data: &Value) -> Vec<HomeItem> {
    list(&data["items"])
        // Put aside by the user
        .filter(|item| item["hold"] != true)
        .filter_map(|item| {
            Some(HomeItem {
                title: words(&item["text"])?,
                detail: None,
                due: words(&item["due"]),
                label: words(&item["from"]),
            })
        })
        .collect()
}

fn failed(data: &Value) -> Vec<HomeItem> {
    let down = list(&data["services_down"]).filter_map(|service| {
        let title = words(service).or_else(|| words(&service["name"]))?;
        Some(HomeItem { title, detail: words(&service["detail"]), due: None, label: Some("Down".into()) })
    });
    let timers = list(&data["timers"]).filter(|timer| timer["ok"] == false).filter_map(|timer| {
        // Its card says that it failed
        Some(HomeItem { title: words(&timer["name"])?, detail: words(&timer["detail"]), ..Default::default() })
    });
    down.chain(timers).collect()
}

fn results(data: &Value) -> Vec<HomeItem> {
    list(&data["jobs"])
        .filter_map(|job| {
            Some(HomeItem {
                title: words(&job["name"])?,
                detail: list(&job["result"]).find_map(words),
                due: None,
                label: words(&job["verdict"]).map(|v| v.replace('_', " ")),
            })
        })
        .collect()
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
        let needs = r#"{"schema": 1, "updated": "2026-01-02T03:04:05-07:00", "stale_after_min": 75, "error": null, "data": {"items": [
            {"from": "web-shop", "text": "Pick a date format", "due": "2026-01-03", "hold": false},
            {"from": "blog", "text": "Later", "due": null, "hold": true}, {"from": "no text"}, 7]}}"#;
        let failed = r#"{"schema": 1, "error": "half of it", "data": {"services_down": ["mail", {"name": "music"}],
            "timers": [{"name": "copy", "ok": false, "detail": "disk full"}, {"name": "clean", "ok": true}, {"name": "unknown"}]}}"#;
        let home = parse(&format!("{needs}{MARK}{failed}{MARK}{MARK}"));
        assert_eq!(home.needs.updated.as_deref(), Some("2026-01-02T03:04:05-07:00"));
        assert_eq!((home.needs.old_after_min, &home.needs.problem), (Some(75), &None));
        assert_eq!(home.needs.items, [HomeItem {
            title: "Pick a date format".into(), detail: None, due: Some("2026-01-03".into()), label: Some("web-shop".into()),
        }]);
        let titles: Vec<&str> = home.failed.items.iter().map(|i| i.title.as_str()).collect();
        assert_eq!((titles, home.failed.problem.as_deref()), (vec!["mail", "music", "copy"], Some("half of it")));
        assert_eq!(home.results.problem.as_deref(), Some("night.json is not in the folder"));
    }

    #[test]
    fn another_form_is_not_guessed() {
        let block = |text| parse(text).needs;
        assert_eq!(block("{\"schema\": 2}").problem.as_deref(), Some("needs.json has a form this app does not know"));
        assert_eq!(block("{\"schema\": 1, \"da").problem.as_deref(), Some("needs.json cannot be read"));
        assert_eq!(block("{\"schema\": 1, \"data\": {\"items\": \"none\"}}").items, []);
    }
}
