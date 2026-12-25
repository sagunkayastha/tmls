//! The files of a session: which paths a reply names, what they are on the host, and their bytes. Only reads. Paths come from a conversation and are not trusted: they reach the
//! host's shell as quoted words or on stdin.

use std::collections::HashSet;

use client_core::files::{Kind, Located};

use crate::connection::quote;

/// A name without a folder is taken for a file only when it ends like one: `3.5` and `e.g.` do not
const ENDINGS: &str = " bmp c cfg conf cpp css csv docx gif go h html ini ipynb java jpeg jpg js json jsx kt lock log \
    lua md mov mp3 mp4 pdf png pptx py rb rs sh sql svg swift tex toml ts tsx txt wav webp xlsx xml yaml yml zip ";

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct HostFile {
    /// Absolute
    pub path: String,
    pub folder: bool,
    pub size: u64,
    /// Seconds since 1970; 0 when it was not asked for
    pub modified: u64,
}

/// The most that [`crate::HostLink::put_file`] takes
pub(crate) const MOST_BYTES: usize = 32 << 20;

/// A name for a file from this device: letters and digits of any script, `.`, `_` and `-`, with a
/// stamp in front (seconds and a random part) so that nothing on the host has it yet
pub(crate) fn own_name(name: &str, stamp: &str) -> String {
    let name = name.rsplit(['/', '\\']).next().unwrap_or("");
    let mut clean = String::new();
    for c in name.chars() {
        let c = if c.is_alphanumeric() || ".-".contains(c) { c } else { '_' };
        if !(c == '_' && clean.ends_with('_')) {
            clean.push(c);
        }
    }
    let clean = clean.trim_matches(['.', '_', '-']);
    let (stem, ending) = match clean.rsplit_once('.') {
        Some((stem, end)) if (1..=10).contains(&end.len()) && end.chars().all(|c| c.is_ascii_alphanumeric()) => {
            (stem, format!(".{}", end.to_ascii_lowercase()))
        }
        _ => (clean, String::new()),
    };
    // A file name has at most 255 bytes
    let stem: String = stem.trim_end_matches(['.', '_', '-']).chars().take(50).collect();
    let stem = if stem.is_empty() { "file" } else { &stem };
    format!("{stamp}-{stem}{ending}")
}

/// Writes stdin to a new file beside the uploads of tmls-web and prints its path. Nothing is left of
/// one that did not arrive whole.
pub(crate) fn put_script(name: &str, size: usize) -> String {
    format!(
        "umask 077; d=\"$HOME/.cache/tmls/images\"; f=\"$d/\"{}; mkdir -p \"$d\" && set -C && cat > \"$f\" || exit 1; \
         [ \"$(wc -c < \"$f\")\" -eq {size} ] || {{ rm -f \"$f\"; exit 4; }}; printf '%s\\n' \"$f\"",
        quote(name)
    )
}

/// The paths of files in a text, as they are written there, each once
#[uniffi::export]
pub fn paths_in(text: String) -> Vec<String> {
    let mut known = HashSet::new();
    text.split(|c: char| c.is_whitespace() || "\"'`<>()[]{}|,;=“”‘’".contains(c))
        .filter_map(path)
        .filter(|path| known.insert(path.to_string()))
        .map(str::to_string)
        .collect()
}

/// The path in one word of a text
fn path(word: &str) -> Option<&str> {
    let mut path = word.trim_matches('*').trim_end_matches(['.', ':', '!', '?', '*', '…']);
    // `main.rs:12` and `main.rs:12:5` name a line
    for _ in 0..2 {
        if let Some((front, line)) = path.rsplit_once(':')
            && !line.is_empty()
            && line.bytes().all(|b| b.is_ascii_digit())
        {
            path = front;
        }
    }
    if path.len() > 1000 || path.contains([':', '*', '$', '\\']) || path.chars().any(char::is_control) {
        return None;
    }
    let name = path.rsplit('/').next()?;
    let ending = name.rsplit_once('.').filter(|(front, _)| !front.is_empty()).map(|(_, ending)| ending);
    let is_ending = |e: &str| (1..=8).contains(&e.len()) && e.bytes().all(|b| b.is_ascii_alphanumeric());
    let fixed = path.strip_prefix("~/").or_else(|| path.strip_prefix('/'));
    let found = match fixed {
        // `/clear` is a command, `//` a comment, and `/a/b/` a folder
        Some(rest) => !rest.starts_with('/') && !rest.ends_with('/') && (rest.contains('/') || ending.is_some_and(is_ending)),
        None if path.contains('/') => ending.is_some_and(|e| is_ending(e) && !e.bytes().all(|b| b.is_ascii_digit())),
        None => ending.is_some_and(|e| ENDINGS.contains(&format!(" {} ", e.to_ascii_lowercase()))),
    };
    found.then_some(path)
}

/// `stat` of the paths on stdin, NUL between them, for [`listed`]: GNU's or the BSDs'
const STAT: &str = "if stat -c %s / >/dev/null 2>&1; then set -- stat -L -c '%Y\t%s\t%f\t%n'; \
     else set -- stat -L -f '%m\t%z\t%Xp\t%N'; fi; xargs -0 \"$@\" -- 2>/dev/null";

/// Prints which of the paths on stdin, one a line, are files, seen from `target`'s pane.
/// Like `client_core::files::locate_argv`, a relative one may also be one folder further down.
pub(crate) fn session_script(target: &str) -> String {
    let target = quote(target);
    format!(
        r#"d=$(tmux display-message -p -t {target} '#{{pane_current_path}}' </dev/null) || d=
cd "$d" 2>/dev/null || cd || exit 1
while IFS= read -r p; do
  case $p in
    /*) ;;
    "~/"*) p=$HOME/${{p#"~/"}} ;;
    *) p=${{p#./}}
      [ -e "$p" ] || {{ n=0; q=; for c in */; do [ -f "$c$p" ] && {{ n=$((n+1)); q=$c$p; }}; done; [ "$n" = 1 ] && p=$q; }}
      p=$PWD/$p ;;
  esac
  [ -f "$p" ] && printf '%s\0' "$p"
done | {{ {STAT}; }}
exit 0"#
    )
}

/// Prints `length` bytes of the file from byte `start`
pub(crate) fn part_script(path: &str, start: u64, length: u32) -> String {
    let path = quote(path);
    format!("[ -f {path} ] && [ -r {path} ] || exit 1; tail -c +{} -- {path} | head -c {length}", start + 1)
}

/// Newest first, each once
pub(crate) fn listed(out: &str) -> Vec<HostFile> {
    let mut files: Vec<_> = out.lines().filter_map(line).collect();
    files.sort_by_key(|file| std::cmp::Reverse(file.modified));
    let mut known = HashSet::new();
    files.retain(|file| known.insert(file.path.clone()));
    files
}

fn line(line: &str) -> Option<HostFile> {
    let mut fields = line.splitn(4, '\t');
    let mut next = || fields.next();
    let (modified, size, mode, path) = (next()?.parse().ok()?, next()?.parse().ok()?, next()?, next()?);
    let kind = u32::from_str_radix(mode, 16).ok()? & 0xf000;
    (path.starts_with('/') && kind == 0x8000).then(|| HostFile { path: path.into(), folder: false, size, modified })
}

pub(crate) fn located(found: Located) -> Option<HostFile> {
    (found.kind != Kind::Other).then(|| HostFile { path: found.path, folder: found.kind == Kind::Dir, size: found.size, modified: 0 })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_picked_file_gets_a_safe_name() {
        for (name, safe) in [("IMG 1.JPG", "7-IMG_1.jpg"), ("../../.ssh/$(x)'.sh", "7-x.sh"), ("Über uns.pdf", "7-Über_uns.pdf"),
            ("", "7-file"), (".bashrc", "7-bashrc"), ("a\nb", "7-a_b")] {
            assert_eq!(own_name(name, "7"), safe);
        }
        assert_eq!(own_name(&"x".repeat(300), "7").len(), 52);
    }

    fn found(text: &str) -> Vec<String> {
        paths_in(text.into())
    }

    #[test]
    fn finds_paths_as_people_write_them() {
        assert_eq!(found("The map is in `/data/out/map.png`, the plan in **notes/plan.md**."), ["/data/out/map.png", "notes/plan.md"]);
        assert_eq!(found("See src/main.rs:12:5 and main.rs:7, then (~/log/today.txt)!"), ["src/main.rs", "main.rs", "~/log/today.txt"]);
        assert_eq!(found("[the page](./out/page.html) and /srv/shop/ twice: /srv/shop/"), ["./out/page.html"]);
        assert_eq!(found("Without an ending: /data/out"), ["/data/out"]);
    }

    #[test]
    fn leaves_other_words_alone() {
        for text in ["either/or", "3.5 of 7.2", "e.g. this", "https://example.com/a.html", "/clear", "1/2.5", "src/*.rs",
                     "// a comment", "example.com", "host:/srv/a.txt", "$HOME/a.txt", ".", "/", "~/", ".md"] {
            assert_eq!(found(text), Vec::<String>::new(), "{text}");
        }
    }

    #[test]
    fn sorts_and_drops_what_is_no_file() {
        let out = "5\t10\t81a4\t/a/old.txt\n9\t20\t81a4\t/a/new\tname.txt\n9\t20\t81a4\t/a/new\tname.txt\n7\t0\t41ed\t/a/dir\n7\t0\t11ed\t/a/pipe\nnoise\n";
        assert_eq!(listed(out).iter().map(|f| f.path.as_str()).collect::<Vec<_>>(), ["/a/new\tname.txt", "/a/old.txt"]);
    }

    #[test]
    fn a_path_is_one_word_for_the_shell() {
        assert!(part_script("/a/$(reboot)'x", 5, 9).contains(r"tail -c +6 -- '/a/$(reboot)'\''x' | head -c 9"));
    }
}
