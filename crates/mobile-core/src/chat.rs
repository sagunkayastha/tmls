//! A Claude conversation as the app shows it, from the JSON lines Claude Code keeps on the host.
//! Only reads. A line it does not know is skipped: the format is Claude Code's own and changes.

use std::collections::{HashMap, HashSet};

use client_core::files::valid_session_id;
use serde_json::Value;

use crate::files::paths_in;

/// How much of a long conversation's end is read when it is opened
const FIRST_BYTES: u64 = 8 << 20;
const MOST_ITEMS: usize = 400;
const MOST_PATHS: usize = 300;
/// Characters of a tool's input and of its output
const MOST_DETAIL: usize = 6000;

#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum ChatKind {
    /// What the user wrote
    User,
    /// Claude's words, in Markdown
    Reply,
    /// A tool Claude used: `text` is its name, `subject` what it was used on, `detail` its input
    Tool,
    /// About the conversation itself: interrupted, an error, a summary
    Note,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ChatItem {
    pub id: String,
    pub kind: ChatKind,
    pub text: String,
    pub subject: String,
    /// For a changed file: lines that start with `+ ` or `- `
    pub detail: String,
    /// What the tool gave back; `None` while it runs
    pub output: Option<String>,
    pub failed: bool,
    /// What Claude asks the user with this tool; empty for every other one
    pub questions: Vec<Question>,
    /// When the line was written, by the record itself: milliseconds since 1970
    pub at: Option<i64>,
    /// A new message starts here. An answer is one message, with its steps, until Claude's turn is over.
    pub begins: bool,
    /// Claude's turn is over with this
    pub ends: bool,
}

/// One question with choices, whole
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Question {
    pub text: String,
    /// More than one choice may be taken
    pub several: bool,
    pub options: Vec<QuestionOption>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct QuestionOption {
    pub label: String,
    pub detail: String,
}

/// Prints `SIZE START` and the lines from byte START to SIZE, without the pictures in them; or
/// `none`, or `later` when a line is only half written. `from` is where the last answer ended.
pub(crate) fn read_script(session_id: &str, from: Option<u64>) -> Option<String> {
    if !valid_session_id(session_id) {
        return None;
    }
    let start = match from {
        // A file that shrank is another file: from the start of its last part
        Some(from) => format!("s={from}; [ \"$s\" -le \"$n\" ] || s=$((n > {FIRST_BYTES} ? n - {FIRST_BYTES} : 0))"),
        None => format!("s=$((n > {FIRST_BYTES} ? n - {FIRST_BYTES} : 0))"),
    };
    Some(format!(
        r#"for f in "$HOME"/.claude/projects/*/{session_id}.jsonl; do
  [ -f "$f" ] || continue
  n=$(($(wc -c < "$f")))
  {start}
  if [ "$s" -lt "$n" ] && [ -n "$(tail -c +$n "$f" | head -c 1)" ]; then echo later; exit; fi
  echo "$n $s"
  [ "$s" -lt "$n" ] && tail -c +$((s + 1)) "$f" | head -c $((n - s)) | LC_ALL=C sed 's/"data":"[A-Za-z0-9+\/=]*"/"data":""/g'
  exit 0
done
echo none"#
    ))
}

/// The conversation so far
#[derive(Default)]
pub(crate) struct Conversation {
    /// Where the next reading starts
    pub next: Option<u64>,
    items: Vec<ChatItem>,
    known: HashSet<String>,
    /// Tools without a result yet, by Claude's id for the use: their item's id
    running: HashMap<String, String>,
    /// The time of the line that is read
    at: Option<i64>,
    /// Claude's turn is not over: what comes next belongs to the same answer
    open: bool,
    /// Claude's message that ended the last turn. It can have several lines, all of the same answer.
    last: Option<String>,
    /// Lines came by [`Conversation::hear`] that nobody has asked for yet
    pub news: bool,
}

impl Conversation {
    /// Takes what [`read_script`] printed. True when there is something new to show.
    pub fn take(&mut self, printed: &str) -> bool {
        let (head, lines) = printed.split_once('\n').unwrap_or((printed, ""));
        let mut numbers = head.split(' ').map(str::parse::<u64>);
        let (Some(Ok(size)), Some(Ok(start))) = (numbers.next(), numbers.next()) else { return false };
        let mut fresh = false;
        if self.next != Some(start) {
            // The first reading, or the file is another one now
            fresh = self.next.is_some();
            *self = Self::default();
        }
        let continues = self.next.is_some() || start == 0;
        self.next = Some(size);
        for line in lines.lines().skip(usize::from(!continues)) {
            fresh |= self.line(line).is_some();
        }
        self.trim();
        fresh
    }

    /// Takes one new line
    pub fn hear(&mut self, line: &str) {
        self.news |= self.line(line).is_some();
        self.trim();
    }

    fn trim(&mut self) {
        if self.items.len() > MOST_ITEMS {
            self.items.drain(..self.items.len() - MOST_ITEMS);
        }
    }

    pub fn items(&self) -> Vec<ChatItem> {
        self.items.clone()
    }

    /// What Claude changed or named, newest first, each once
    pub fn paths(&self) -> Vec<String> {
        const CHANGES: [&str; 4] = ["Edit", "MultiEdit", "Write", "NotebookEdit"];
        let mut known = HashSet::new();
        self.items
            .iter()
            .rev()
            .flat_map(|item| match item.kind {
                ChatKind::Tool if CHANGES.contains(&item.text.as_str()) && !item.failed => vec![item.subject.clone()],
                ChatKind::Reply => paths_in(item.text.clone()),
                _ => Vec::new(),
            })
            .filter(|path| known.insert(path.clone()))
            .take(MOST_PATHS)
            .collect()
    }

    fn add(&mut self, id: String, kind: ChatKind, text: String) -> Option<()> {
        // A resumed conversation repeats its earlier lines
        if text.is_empty() || !self.known.insert(id.clone()) {
            return None;
        }
        self.items.push(ChatItem {
            id, kind, text, subject: String::new(), detail: String::new(), output: None, failed: false, questions: Vec::new(),
            at: self.at, begins: kind == ChatKind::User, ends: false,
        });
        if matches!(kind, ChatKind::User | ChatKind::Note) {
            (self.open, self.last) = (false, None);
        }
        Some(())
    }

    /// `Some` when the line changed something
    fn line(&mut self, line: &str) -> Option<()> {
        let entry: Value = serde_json::from_str(line).ok()?;
        let is = |name: &str| entry[name].as_bool() == Some(true);
        let id = entry["uuid"].as_str()?;
        // A helper's own conversation, and what Claude Code tells Claude about itself
        if is("isSidechain") || is("isMeta") {
            return None;
        }
        self.at = entry["timestamp"].as_str().and_then(moment);
        let content = &entry["message"]["content"];
        match entry["type"].as_str()? {
            "user" if is("isCompactSummary") => {
                self.add(id.into(), ChatKind::Note, "The conversation up to here was summarised".into())
            }
            "user" => self.add_user(id, content),
            // Written while Claude worked: it has read it between two steps
            "attachment" => {
                let queued = &entry["attachment"];
                let from = queued["origin"]["kind"].as_str().unwrap_or("human");
                let typed = queued["type"] == "queued_command" && queued["commandMode"] == "prompt" && from == "human";
                if typed && queued["isMeta"] != true { self.add_user(id, &queued["prompt"]) } else { None }
            }
            "assistant" => {
                let kind = if is("isApiErrorMessage") { ChatKind::Note } else { ChatKind::Reply };
                let message = entry["message"]["id"].as_str().map(str::to_string);
                let begins = kind == ChatKind::Reply && !self.open && (message.is_none() || message != self.last);
                let before = self.items.len();
                let changed = self.add_claude(id, content, kind);
                let over = entry["message"]["stop_reason"].as_str().is_some_and(|reason| reason != "tool_use");
                if kind == ChatKind::Reply && self.items.len() > before {
                    self.items[before].begins = begins;
                    self.open = true;
                    if let Some(item) = self.items.last_mut() {
                        item.ends = over;
                    }
                }
                if over {
                    (self.open, self.last) = (false, message);
                }
                changed
            }
            _ => None,
        }
    }

    fn add_user(&mut self, id: &str, content: &Value) -> Option<()> {
        if let Some(text) = content.as_str() {
            return self.wrote(id.into(), text);
        }
        let mut changed = None;
        let mut pictures = 0;
        for (i, block) in content.as_array()?.iter().enumerate() {
            match block["type"].as_str() {
                Some("text") => {
                    let text = block["text"].as_str().unwrap_or_default();
                    changed = self.wrote(format!("{id}.{i}"), text).or(changed);
                }
                Some("image") => pictures += 1,
                Some("tool_result") => changed = self.result(block).or(changed),
                _ => {}
            }
        }
        if pictures > 0 {
            let text = if pictures == 1 { "Picture".to_string() } else { format!("{pictures} pictures") };
            changed = self.add(format!("{id}.pictures"), ChatKind::Note, text).or(changed);
        }
        changed
    }

    fn wrote(&mut self, id: String, text: &str) -> Option<()> {
        if text.starts_with("[Request interrupted by user") {
            return self.add(id, ChatKind::Note, "Interrupted".into());
        }
        self.add(id, ChatKind::User, typed(text)?)
    }

    fn add_claude(&mut self, id: &str, content: &Value, kind: ChatKind) -> Option<()> {
        let mut changed = None;
        for (i, block) in content.as_array()?.iter().enumerate() {
            let id = format!("{id}.{i}");
            match block["type"].as_str() {
                Some("text") => {
                    let text = block["text"].as_str().unwrap_or_default().trim();
                    if self.add(id, kind, text.into()).is_some() {
                        self.items.last_mut()?.failed = kind == ChatKind::Note;
                        changed = Some(());
                    }
                }
                Some("tool_use") => {
                    let name = block["name"].as_str().unwrap_or("Tool");
                    if self.add(id.clone(), ChatKind::Tool, name.into()).is_some() {
                        let item = self.items.last_mut()?;
                        (item.subject, item.detail) = used_on(&block["input"]);
                        if name == "AskUserQuestion" {
                            item.questions = questions(&block["input"]).unwrap_or_default();
                        }
                        if let Some(used) = block["id"].as_str() {
                            self.running.insert(used.into(), id);
                        }
                        changed = Some(());
                    }
                }
                _ => {}
            }
        }
        changed
    }

    fn result(&mut self, block: &Value) -> Option<()> {
        let id = self.running.remove(block["tool_use_id"].as_str()?)?;
        let item = self.items.iter_mut().rev().find(|item| item.id == id)?;
        let text = match &block["content"] {
            Value::String(text) => text.clone(),
            Value::Array(parts) => parts.iter().filter_map(|p| p["text"].as_str()).collect::<Vec<_>>().join("\n"),
            _ => String::new(),
        };
        item.output = Some(short(text.trim_end()));
        item.failed = block["is_error"].as_bool() == Some(true);
        Some(())
    }
}

/// `2026-05-04T09:30:00.250Z` in milliseconds since 1970
fn moment(text: &str) -> Option<i64> {
    let (day, time) = text.strip_suffix('Z')?.split_once('T')?;
    let mut parts = day.splitn(3, '-').map(|n| n.parse::<i64>().ok());
    let (year, month, day) = (parts.next()??, parts.next()??, parts.next()??);
    let mut parts = time.splitn(3, ':');
    let (hour, minute) = (parts.next()?.parse::<i64>().ok()?, parts.next()?.parse::<i64>().ok()?);
    let seconds = parts.next()?.parse::<f64>().ok()?;
    let sound = (1970..10_000).contains(&year) && (1..=12).contains(&month) && (1..=31).contains(&day)
        && (0..24).contains(&hour) && (0..60).contains(&minute) && (0.0..61.0).contains(&seconds);
    if !sound {
        return None;
    }
    // Years that begin in March have the leap day at their end
    let (year, month) = if month > 2 { (year, month - 3) } else { (year - 1, month + 9) };
    let days = 365 * year + year / 4 - year / 100 + year / 400 + (153 * month + 2) / 5 + day - 1 - 719_468;
    Some(((days * 24 + hour) * 60 + minute) * 60_000 + (seconds * 1000.0) as i64)
}

/// None when a part is missing: half a question would mislead
fn questions(input: &Value) -> Option<Vec<Question>> {
    let words = |value: &Value| value.as_str().map(str::trim).filter(|s| !s.is_empty()).map(str::to_string);
    input["questions"].as_array()?.iter().map(|question| {
        let options = question["options"].as_array()?.iter().map(|option| {
            Some(QuestionOption { label: words(&option["label"])?, detail: words(&option["description"]).unwrap_or_default() })
        });
        Some(Question {
            text: words(&question["question"])?,
            several: question["multiSelect"].as_bool() == Some(true),
            options: options.collect::<Option<_>>()?,
        })
    }).collect()
}

fn short(text: &str) -> String {
    match text.char_indices().nth(MOST_DETAIL) {
        Some((end, _)) => format!("{}\n… cut here, the rest is in the terminal", &text[..end]),
        None => text.to_string(),
    }
}

/// The text between `<name>` and `</name>`
fn within<'a>(text: &'a str, name: &str) -> Option<&'a str> {
    let (_, rest) = text.split_once(&format!("<{name}>"))?;
    Some(rest.split_once(&format!("</{name}>"))?.0.trim())
}

/// What a person typed. Claude Code puts its own notices into user entries, each in a tag whose
/// name has a hyphen; a typed `/command` is in such tags too.
fn typed(text: &str) -> Option<String> {
    let mut text = text.to_string();
    const REMINDER: (&str, &str) = ("<system-reminder>", "</system-reminder>");
    while let Some(start) = text.find(REMINDER.0) {
        let end = text[start..].find(REMINDER.1).map_or(text.len(), |end| start + end + REMINDER.1.len());
        text.replace_range(start..end, "");
    }
    let text = text.trim();
    if let Some(tag) = text.strip_prefix('<').and_then(|rest| rest.split(['>', ' ']).next())
        && tag.contains('-')
        && tag.bytes().all(|b| b.is_ascii_lowercase() || b == b'-')
    {
        let command = within(text, "command-name")?;
        let words = within(text, "command-args").unwrap_or_default();
        return Some(format!("{command} {words}").trim().to_string());
    }
    (!text.is_empty()).then(|| text.to_string())
}

/// One line that says what a tool is used on, and its input in full
fn used_on(input: &Value) -> (String, String) {
    let text = |name: &str| input[name].as_str();
    let subject = ["file_path", "notebook_path", "description", "command", "pattern", "query", "url", "skill", "path"]
        .iter()
        .find_map(|name| text(name))
        .and_then(|text| text.lines().next())
        .unwrap_or_default();
    let signed = |sign: &str, text: &str| text.lines().map(|line| format!("{sign} {line}\n")).collect::<String>();
    let change = |edit: &Value| {
        let (old, new) = (edit["old_string"].as_str()?, edit["new_string"].as_str()?);
        Some(signed("-", old) + &signed("+", new))
    };
    let detail = if let Some(command) = text("command") {
        command.to_string()
    } else if let Some(change) = change(input) {
        change
    } else if let Some(edits) = input["edits"].as_array() {
        edits.iter().filter_map(change).collect()
    } else if let (Some(_), Some(content)) = (text("file_path"), text("content")) {
        signed("+", content)
    } else {
        input
            .as_object()
            .into_iter()
            .flatten()
            .map(|(name, value)| format!("{name}: {}\n", value.as_str().map_or_else(|| value.to_string(), str::to_string)))
            .collect()
    };
    (subject.chars().take(200).collect(), short(detail.trim_end()))
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "00000000-0000-4000-8000-000000000001";

    fn read(lines: &[&str]) -> Vec<ChatItem> {
        let mut chat = Conversation::default();
        let text = lines.join("\n") + "\n";
        chat.take(&format!("{} 0\n{text}", text.len()));
        chat.items()
    }

    fn brief(items: &[ChatItem]) -> Vec<(ChatKind, &str)> {
        items.iter().map(|item| (item.kind, item.text.as_str())).collect()
    }

    #[test]
    fn an_answer_is_one_message_until_the_turn_is_over() {
        let user = |id: &str, text: &str| format!(r#"{{"type":"user","uuid":"{id}","timestamp":"2026-03-01T00:00:01.500Z","message":{{"content":"{text}"}}}}"#);
        let claude = |id: &str, message: &str, block: &str, stop: &str| {
            format!(r#"{{"type":"assistant","uuid":"{id}","timestamp":"2026-03-01T09:30:00.000Z","message":{{"id":"{message}","stop_reason":"{stop}","content":[{block}]}}}}"#)
        };
        let text = r#"{"type":"text","text":"x"}"#;
        let think = r#"{"type":"thinking","thinking":"hm"}"#;
        let tool = r#"{"type":"tool_use","id":"t","name":"Bash","input":{}}"#;
        let lines = [
            user("u", "Water the plants"),
            // One answer: words, a step, a thought that already says it is the end, two texts
            claude("a", "m1", text, "tool_use"),
            claude("b", "m1", tool, "tool_use"),
            claude("c", "m2", think, "end_turn"),
            claude("d", "m2", text, "end_turn"),
            claude("e", "m2", text, "end_turn"),
            // Two more, and nobody wrote in between
            claude("f", "m3", text, "end_turn"),
            claude("g", "m4", tool, "tool_use"),
            claude("h", "m5", text, "end_turn"),
            user("v", "Thanks"),
            claude("i", "m6", text, "end_turn"),
        ];
        let items = read(&lines.iter().map(String::as_str).collect::<Vec<_>>());
        let of = |which: fn(&ChatItem) -> bool| items.iter().filter(|i| which(i)).map(|i| &i.id[..1]).collect::<String>();
        assert_eq!(of(|_| true), "uabdefghvi");
        assert_eq!(of(|i| i.begins), "uafgvi");
        assert_eq!(of(|i| i.ends), "defhi");
        assert_eq!((items[0].at, items[1].at), (Some(1_772_323_201_500), Some(1_772_357_400_000)));
    }

    #[test]
    fn shows_what_the_user_wrote_while_claude_worked() {
        let queued = |id: &str, fields: &str| format!(r#"{{"type":"attachment","uuid":"{id}","timestamp":"2026-03-01T00:00:02Z","attachment":{{"type":"queued_command","prompt":"Also the pots","commandMode":{fields}}}}}"#);
        let step = r#"{"type":"assistant","uuid":"a","message":{"id":"m1","stop_reason":"tool_use","content":[{"type":"text","text":"x"}]}}"#;
        let more = r#"{"type":"assistant","uuid":"b","message":{"id":"m2","stop_reason":"end_turn","content":[{"type":"text","text":"y"}]}}"#;
        let lines = [
            step.to_string(),
            queued("n", r#""task-notification","origin":{"kind":"task-notification"}"#),
            queued("p", r#""prompt","isMeta":true,"origin":{"kind":"peer"}"#),
            queued("u", r#""prompt","origin":{"kind":"human"}"#),
            more.to_string(),
        ];
        let items = read(&lines.iter().map(String::as_str).collect::<Vec<_>>());
        let seen: Vec<_> = items.iter().map(|i| (&i.id[..1], i.kind, i.begins)).collect();
        assert_eq!(seen, [("a", ChatKind::Reply, true), ("u", ChatKind::User, true), ("b", ChatKind::Reply, true)]);
        assert_eq!((items[1].text.as_str(), items[1].at), ("Also the pots", Some(1_772_323_202_000)));
    }

    #[test]
    fn reads_the_time_of_a_line() {
        assert_eq!(moment("2024-02-29T00:00:00Z"), Some(1_709_164_800_000));
        assert_eq!(moment("1970-01-01T00:00:00.000Z"), Some(0));
        for wrong in ["", "yesterday", "2026-13-01T00:00:00Z", "2026-03-01T00:00:00", "2026-03-01T25:00:00Z", "2026-03-01", "Z", "TZ"] {
            assert_eq!(moment(wrong), None, "{wrong}");
        }
    }

    #[test]
    fn words_tools_and_results() {
        let items = read(&[
            r#"{"type":"user","uuid":"a","message":{"role":"user","content":"Water the plants"}}"#,
            r#"{"type":"assistant","uuid":"b","message":{"content":[{"type":"thinking","thinking":"hm"},{"type":"text","text":"On it."}]}}"#,
            r#"{"type":"assistant","uuid":"c","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"water --all\necho ok","description":"Water them"}}]}}"#,
            r#"{"type":"assistant","uuid":"d","message":{"content":[{"type":"tool_use","id":"t2","name":"Edit","input":{"file_path":"/garden/list.txt","old_string":"dry","new_string":"wet\ngreen"}}]}}"#,
            r#"{"type":"user","uuid":"e","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"no water"}],"is_error":true}]}}"#,
        ]);
        assert_eq!(brief(&items), [
            (ChatKind::User, "Water the plants"), (ChatKind::Reply, "On it."), (ChatKind::Tool, "Bash"), (ChatKind::Tool, "Edit"),
        ]);
        assert_eq!((items[2].subject.as_str(), items[2].detail.as_str()), ("Water them", "water --all\necho ok"));
        assert_eq!((items[2].output.as_deref(), items[2].failed), (Some("no water"), true));
        assert_eq!((items[3].subject.as_str(), items[3].detail.as_str()), ("/garden/list.txt", "- dry\n+ wet\n+ green"));
        assert_eq!(items[3].output, None);
    }

    #[test]
    fn a_question_has_its_choices() {
        let ask = r#"{"type":"assistant","uuid":"a","message":{"content":[{"type":"tool_use","id":"t1","name":"AskUserQuestion","input":{"questions":[
            {"question":"Which bed?","header":"Bed","multiSelect":true,"options":[{"label":"North","description":"In the shade"},{"label":"South"}]}]}}]}}"#
            .replace('\n', "");
        let items = read(&[&ask]);
        let option = |label: &str, detail: &str| QuestionOption { label: label.into(), detail: detail.into() };
        assert_eq!(items[0].questions, [Question {
            text: "Which bed?".into(), several: true, options: vec![option("North", "In the shade"), option("South", "")],
        }]);
        // Half of it would mislead
        assert_eq!(read(&[&ask.replace(r#""label":"South""#, r#""name":"South""#)])[0].questions, []);
        assert_eq!(read(&[&ask, r#"{"type":"user","uuid":"b","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"North"}]}}"#])[0].output.as_deref(), Some("North"));
    }

    #[test]
    fn names_its_files_newest_first() {
        let mut chat = Conversation::default();
        let text = [
            r#"{"type":"assistant","uuid":"a","message":{"content":[{"type":"text","text":"The list is in /garden/list.txt."}]}}"#,
            r#"{"type":"assistant","uuid":"b","message":{"content":[{"type":"tool_use","id":"t1","name":"Write","input":{"file_path":"/garden/plan.md","content":"x"}},{"type":"tool_use","id":"t2","name":"Read","input":{"file_path":"/garden/old.txt"}},{"type":"tool_use","id":"t3","name":"Edit","input":{"file_path":"/garden/no.txt"}}]}}"#,
            r#"{"type":"user","uuid":"c","message":{"content":[{"type":"tool_result","tool_use_id":"t3","content":"rejected","is_error":true}]}}"#,
            r#"{"type":"assistant","uuid":"d","message":{"content":[{"type":"text","text":"See `bed.png` and /garden/list.txt."}]}}"#,
        ].join("\n") + "\n";
        chat.take(&format!("{} 0\n{text}", text.len()));
        assert_eq!(chat.paths(), ["bed.png", "/garden/list.txt", "/garden/plan.md"]);
    }

    #[test]
    fn unknown_and_broken_lines_are_skipped() {
        let items = read(&[
            r#"{"type":"user","uuid":"a","message":{"content":"one"}}"#,
            "", "not json", "[]", "7", "null", r#"{"type":7,"uuid":[]}"#,
            r#"{"type":"never-seen","uuid":"b","message":{"content":"x"}}"#,
            r#"{"type":"assistant","uuid":"c"}"#,
            r#"{"type":"assistant","uuid":"d","message":{"content":[{"type":"new-block"},{"type":"tool_use"},7]}}"#,
            r#"{"type":"user","uuid":"e","message":{"content":[{"type":"tool_result","tool_use_id":"nobody"}]}}"#,
            r#"{"type":"user","uuid":"f","message":{"content":"two"}}"#,
        ]);
        assert_eq!(brief(&items), [(ChatKind::User, "one"), (ChatKind::Tool, "Tool"), (ChatKind::User, "two")]);
    }

    #[test]
    fn only_what_a_person_typed_is_theirs() {
        assert_eq!(typed("a <b> c").as_deref(), Some("a <b> c"));
        assert_eq!(typed("<div>hello</div>").as_deref(), Some("<div>hello</div>"));
        assert_eq!(typed("hi<system-reminder>x</system-reminder>").as_deref(), Some("hi"));
        assert_eq!(typed("<task-notification>x</task-notification>"), None);
        assert_eq!(typed("<command-name>/model</command-name><command-args>big</command-args>").as_deref(), Some("/model big"));
        assert_eq!(typed("<system-reminder>open end"), None);
        let items = read(&[
            r#"{"type":"user","uuid":"a","isMeta":true,"message":{"content":"x"}}"#,
            r#"{"type":"user","uuid":"b","isSidechain":true,"message":{"content":"x"}}"#,
            r#"{"type":"user","uuid":"c","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#,
            r#"{"type":"assistant","uuid":"d","isApiErrorMessage":true,"message":{"content":[{"type":"text","text":"Overloaded"}]}}"#,
        ]);
        assert_eq!(brief(&items), [(ChatKind::Note, "Interrupted"), (ChatKind::Note, "Overloaded")]);
        assert!(items[1].failed);
    }

    #[test]
    fn it_goes_on_where_it_stopped() {
        let line = |id: &str| format!(r#"{{"type":"user","uuid":"{id}","message":{{"content":"{id}"}}}}"#);
        let mut chat = Conversation::default();
        assert!(!chat.take("none\n"));
        assert!(!chat.take("later\n"));
        assert_eq!(chat.next, None);
        // The first part starts in the middle of a line
        assert!(chat.take(&format!("900 500\nalf a line\"}}\n{}\n", line("one"))));
        assert!(!chat.take("900 900\n"));
        assert!(chat.take(&format!("950 900\n{}\n", line("two"))));
        assert!(!chat.take(&format!("990 950\n{}\n", line("two"))), "the same line again");
        assert_eq!(brief(&chat.items()), [(ChatKind::User, "one"), (ChatKind::User, "two")]);
        // Another file
        assert!(chat.take(&format!("40 0\n{}\n", line("new"))));
        assert_eq!(brief(&chat.items()), [(ChatKind::User, "new")]);
    }

    #[test]
    fn only_a_session_id_goes_into_the_script() {
        assert!(read_script("x; rm", None).is_none());
        assert!(read_script(ID, Some(12)).unwrap().contains("s=12;"));
    }
}
