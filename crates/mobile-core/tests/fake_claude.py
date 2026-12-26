#!/usr/bin/env python3
"""A made-up Claude for the tests: `fake_claude.py NAME ask|edit|menu|idle|work|tables|long|times`.

It draws the parts of Claude Code's screen that tmls reads, keeps a status file and a
conversation under $HOME/.claude, answers its dialog and takes messages. Everything it says is
invented. Only the Python standard library.
"""
import json
import os
import re
import select
import subprocess
import sys
import termios
import time
import tty
import uuid

name, start = sys.argv[1:3]
HOME = os.path.join(os.environ["HOME"], ".claude")
ID = str(uuid.uuid5(uuid.NAMESPACE_URL, name))
RECORD = os.path.join(HOME, "projects", "made-up", ID + ".jsonl")
STATUS = os.path.join(HOME, "sessions", f"{os.getpid()}.json")
TOPICS = {
    "ask": ("Split the orders table", "Make payments a table of their own.",
            "I will move the payment columns first, then change the two queries that read them.",
            "All **12 tests** pass. The plan is in `plan.md`, the drawing in chart.png. The next step changes the staging database, so I need your yes."),
    "edit": ("Fix the greeting", "The greeting has a typo.",
             "I found it in `greeting.txt`.", "One word changes:"),
    "menu": ("Choose a colour", "Give the page an accent colour.", "Two fit well.", "Which one do you like?"),
    "idle": ("Export command", "Add an export command.",
             "## Export\n\nIt writes three formats:\n\n- `csv`\n- `json`\n- plain text\n\n```sh\nnotes export --format csv\n```",
             "Done. The help text names all three."),
    "tables": ("Garden plan", "Show me what is open.",
               "| Bed | Plant | What to do | Tool | When it is best done | Who |\n|---|---|---|---|---|---|\n" + "\n".join(
                   f"| {n} | {p} | {w} | `{t}` | {d} | {o} |" for n, p, w, t, d, o in (
                       (1, "Strawberries", "Cut the runners and put **new straw** under the fruit", "scissors", "Before the first warm week", "Kim"),
                       (2, "Beans", "Build a frame of six poles, tied at the top", "rope-and-poles", "After the last night frost", "Alex"),
                       (3, "Rhubarb", "Nothing", "none", "Next year", "nobody yet"))),
               "| # | Question | My advice |\n|---|---|---|\n" + "\n".join(
                   f"| **{n}** | {q} | {a} |" for n, (q, a) in enumerate((
                       ("Water the beds early in the morning and again in the evening while it is hot?", "Yes"),
                       ("Start with only the small greenhouse? I ask again before the large one, which needs twelve new panes.", "Yes"),
                       ("Sow the carrots in two rows, with **one hand of sand** in each metre, so that they do not stand too close?", "Yes"),
                       ("Buy the blue pots?", "No"),
                       ("Put the six small jobs into one afternoon? The list is in `jobs-for-may`, with the time for each.", "Yes"),
                       ("Paint the shed and mend its door?", "Yes"),
                       ("Move the bench?", "Yes"),
                       ("Mow the lawn?", "Yes"),
                       ("Open the gate `north-2`: put a lock on it?", "Yes"),
                       ("Old seeds: give the ones from three years ago to the birds, the rest to the neighbours and the school?", "Yes"),
                       ("Leaves on the path: sweep them together and keep them for the hedgehogs?", "Yes"),
                       ("The apples looked wrong last autumn: may somebody look up which tree they came from?", "Yes"),
                       ("Measure the rain for four weeks, do not promise a better harvest, and leave out the days on which the barrel ran over?", "Yes to all 3"),
                       ("May the neighbours know that we have a well of our own?", "Yes"),
                       ("Pond: **(a)** plan it with the stream, **(b)** first find out why it is empty every August, or **(c)** stop?", "b")), 1))),
    "work": ("Search index", "Build the search index.", "Reading the pages first.", "The index is at 62%."),
}
TOPICS["long"] = ("Sort the library", "Sort the library by shelf.", "I begin with the first shelf.", "All 100 shelves are sorted.")
TOPICS["times"] = ("Water the garden", "Water the garden.", "I look at the beds first.", "The rain has begun, so I stopped the water. Nothing else to do today.")
COMMAND = "make migrate ENV=staging \\\n  && make check ENV=staging"


# When the lines of the first record were written: a minute apart from here on, then the real time
then = None


def write(entry):
    global then
    entry.setdefault("uuid", str(uuid.uuid4()))
    entry["timestamp"] = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(then or time.time()))
    if then:
        then = min(then + 60, time.time())
    entry["sessionId"] = ID
    with open(RECORD, "a") as f:
        f.write(json.dumps(entry, separators=(",", ":")) + "\n")


def said(text, over=True):
    write({"type": "assistant", "message": {"role": "assistant", "model": "claude-opus-5-6",
           "id": "msg_" + uuid.uuid4().hex, "stop_reason": "end_turn" if over else "tool_use",
           "content": [{"type": "text", "text": text}],
           "usage": {"input_tokens": 1000, "cache_read_input_tokens": 230000}}})


def typed(text):
    write({"type": "user", "message": {"role": "user", "content": text}})


def used(tool, given, result):
    use = str(uuid.uuid4())
    write({"type": "assistant", "message": {"role": "assistant", "model": "claude-opus-5-6",
           "id": "msg_" + uuid.uuid4().hex, "stop_reason": "tool_use",
           "content": [{"type": "tool_use", "id": use, "name": tool, "input": given}],
           "usage": {"input_tokens": 1000, "cache_read_input_tokens": 230000}}})
    write({"type": "user", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": use, "content": result}]}})


def status(now, waits=None):
    pane = subprocess.run(["tmux", "display-message", "-p", "-t", os.environ["TMUX_PANE"],
                           "#{session_name}:#{window_id}.#{pane_id}"], capture_output=True, text=True).stdout.strip()
    data = {"pid": os.getpid(), "sessionId": ID, "kind": "interactive", "name": TOPICS[start][0], "status": now,
            "statusUpdatedAt": int(time.time() * 1000), "tmux": pane}
    if waits:
        data["waitingFor"] = waits
    with open(STATUS + ".new", "w") as f:
        f.write(json.dumps(data, separators=(",", ":")))
    os.replace(STATUS + ".new", STATUS)


def draw(*parts):
    rule = "─" * 80
    dashes = "╌" * 80
    text = "\n".join(parts).replace("RULE", rule).replace("DASHES", dashes)
    sys.stdout.write("\033[2J\033[H" + text)
    sys.stdout.flush()


def box(last):
    draw(f"● {last}", "", "RULE", "❯ ", "RULE", "  ? for shortcuts", "\033[4;3H")
    # Lines end with a plain newline above, so the cursor stands in the box again
    status("idle")


def key(wait=None):
    if wait is not None and not select.select([0], [], [], wait)[0]:
        return ""
    return os.read(0, 4096).decode(errors="replace")


def ask(kind):
    if kind == "ask":
        # The newer look of Claude Code, with the edge under it; the edit has the older one
        body = [" Bash command", " Migrate staging", "", "DASHES", *(" " + line for line in COMMAND.split("\n")), "DASHES", ""]
        question = "Do you want to proceed?"
        foot = [" tab to amend · esc to cancel", "─" * 66 + " orders ─"]
    else:
        body = [" Edit file", " greeting.txt", "DASHES", " 1 -Helo there", " 1 +Hello there", "DASHES"]
        question = "Do you want to make this edit to greeting.txt?"
        foot = [" Esc to cancel · Tab to amend"]
    draw("● " + TOPICS[kind][3], "", "RULE", *body, " " + question, " ❯ 1. Yes",
         "   2. Yes, and don't ask again this time", "   3. No", "", *foot)
    status("waiting", "permission prompt")
    while True:
        pressed = key()
        # Enter takes the choice that is marked: the first
        if pressed in ("1", "2", "\r"):
            if kind == "ask":
                used("Bash", {"command": COMMAND, "description": "Migrate staging"}, "2 tables changed\nchecks passed")
            else:
                used("Edit", {"file_path": "greeting.txt", "old_string": "Helo there", "new_string": "Hello there"}, "ok")
            said("That worked.")
            return box("That worked.")
        if pressed == "\033":
            write({"type": "user", "message": {"content": [{"type": "text", "text": "[Request interrupted by user for tool use]"}]}})
            return box("Stopped.")


def menu():
    draw("RULE", " Which colour?", "", " ❯ 1. Teal", "   2. Plum", "",
         " Enter to select · Tab/Arrow keys to navigate · Esc to cancel")
    status("waiting", "input needed")
    while key() not in ("\r", "\n", "\033", "1", "2"):
        pass
    box("Noted.")


def work():
    n = 62
    text = ""
    while True:
        draw(f"● The index is at {n}%.", "", f"✻ Indexing… ({n}s · esc to interrupt)", "", "RULE", "❯ ", "RULE",
             "  ⏵⏵ esc to interrupt")
        if n == 62:
            status("busy")
        text += key(2)
        if "\033[200~Ask me" in text:
            # The question comes up before the Enter does
            time.sleep(0.05)
            return ask("ask")
        done = re.fullmatch(r"\033\[200~(.*)\033\[201~[\r\n]", text, re.S)
        if done:
            # Read between two steps, as Claude Code writes it down
            write({"type": "attachment", "attachment": {"type": "queued_command", "prompt": done.group(1).replace("\r", "\n"),
                   "commandMode": "prompt", "origin": {"kind": "human"}}})
            said("I read that while I work.", over=False)
            text = ""
        if text == "\033":
            write({"type": "user", "message": {"content": "[Request interrupted by user]"}})
            return box("Stopped.")
        n = min(n + 1, 99)


os.makedirs(os.path.dirname(RECORD), exist_ok=True)
os.makedirs(os.path.dirname(STATUS), exist_ok=True)
if not os.path.exists(RECORD):
    _, wish, first, last = TOPICS[start]
    # So that a day changes in the garden's chat
    then = time.time() - (26 * 3600 if start == "times" else 7200)
    write({"type": "never-heard-of", "made": "up"})
    typed(wish)
    said(first, over=False)
    used("Read", {"file_path": "/made/up/orders.sql"}, "create table orders (id bigint);")
    if start == "ask":
        used("Edit", {"file_path": "/made/up/014_payments.sql", "old_string": "alter table orders add paid numeric;",
                      "new_string": "create table payments (\n  order_id bigint references orders(id),\n  amount numeric(10,2) not null\n);"}, "ok")
        used("Bash", {"command": "make test", "description": "Run the tests"}, "12 passed")
    if start == "long":
        # 300 messages, as a long day of work leaves them
        for n in range(1, 101):
            typed(f"Go on with shelf {n}, and tell me what stands there.")
            used("Bash", {"command": f"shelf --count {n}", "description": f"Count shelf {n}"}, f"{n * 7} books")
            said(f"Shelf **{n}** has {n * 7} books. " + "They are sorted by the name of the writer, then by the year, and the ones that are lent out have a card in their place. " * 2
                 + (f"\n\n| Row | Subject | What I did | Books |\n|---|---|---|---|\n" + "\n".join(
                     f"| {r} | {s} | Moved the tall ones to the *left*, and put `card-{n}-{r}` in the gap | {n + r} |"
                     for r, s in enumerate(("Gardens and what grows in them", "Rivers", "Old maps of towns that are not there any more", "Bread"), 1)) if n % 3 == 0 else "")
                 + (f"\n\n```python\nfor book in shelf({n}):\n    if book.year < 1900:\n        book.move(to=\"cellar\", because=\"the light on this side of the room is too strong for old paper\")\n```\n\n1. The first row is full\n2. The second has room for `{n}` more" if n % 3 == 1 else ""))
            if n % 10 == 0:
                used("Edit", {"file_path": f"/made/up/shelf-{n}.txt", "old_string": "open", "new_string": "\n".join(f"row {r}: sorted" for r in range(1, 9))}, "ok")
    if start == "times":
        # One answer in parts, then answers in a row that nobody asked for: a clock wakes this Claude
        said("Bed 3 is dry, the others are not.", over=False)
        used("Bash", {"command": "water --bed 3", "description": "Water bed 3"}, "40 litres")
        said("**Bed 3 has its water.** I look again in the evening.")
        then = time.time() - 3 * 3600
        said("Bed 3 is still wet, so nothing to do.")
        said("Bed 1 is dry now. It gets 20 litres, and I write the amount into `garden.md`.")
        used("Bash", {"command": "water --bed 1", "description": "Water bed 1"}, "20 litres")
        said("Bed 1 has its water.")
        typed("Thanks! And the pots?")
        said("The pots are full.")
        said("One more look at the sky: clouds in the west.")
    said(last)
    if start == "menu":
        write({"type": "assistant", "message": {"role": "assistant", "model": "claude-opus-5-6",
               "content": [{"type": "tool_use", "id": str(uuid.uuid4()), "name": "AskUserQuestion", "input": {"questions": [
                   {"question": "Which colour?", "header": "Colour", "multiSelect": False, "options": [
                       {"label": "Teal", "description": "Calm, and easy to read on white"},
                       {"label": "Plum", "description": "Warmer, close to the logo"}]}]}}],
               "usage": {"input_tokens": 1000, "cache_read_input_tokens": 230000}}})

old = termios.tcgetattr(0)
tty.setcbreak(0)
sys.stdout.write("\033[?2004h")
try:
    {"ask": lambda: ask("ask"), "edit": lambda: ask("edit"), "menu": menu, "work": work,
     "idle": lambda: box(TOPICS["idle"][3]), "tables": lambda: box("That is all."), "long": lambda: ask("ask"), "times": lambda: box(TOPICS["times"][3])}[start]()
    text = ""
    while True:
        text += key()
        # A message is a paste, then Enter
        done = re.fullmatch(r"\033\[200~(.*)\033\[201~[\r\n]", text, re.S)
        if done:
            wish = done.group(1).replace("\r", "\n")
            typed(wish)
            if wish == "Ask me":
                ask("ask")
                text = ""
                continue
            status("busy")
            draw("✻ Thinking… (1s · esc to interrupt)", "", "RULE", "❯ ", "RULE")
            time.sleep(0.5)
            answer = f"You wrote {len(wish)} characters. Noted."
            words = answer.split()
            for n in range(1, len(words) + 1):
                draw("● " + " ".join(words[:n]), "", "✻ Thinking… (2s · esc to interrupt)", "", "RULE", "❯\u00a0", "RULE")
                time.sleep(1)
            said(answer)
            box("Noted.")
            text = ""
        elif text.isprintable() and text:
            draw("● Noted.", "", "RULE", "❯ " + text, "RULE", "  ? for shortcuts")
            text = ""
        elif text and not text.startswith("\033[200~"):
            text = ""
finally:
    termios.tcsetattr(0, termios.TCSADRAIN, old)
    os.unlink(STATUS)
