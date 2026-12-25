# Runs on the host while the app listens, and prints a line only when something changed:
#   {"list": TEXT}   the text client-core's LISTING_SCRIPT prints, made with far fewer processes
#   {"beat": CLOCK}  the last list still holds, at this time
#   {"chat": ID}     this conversation's file has grown
#   {"slow": NAME}   this program does not come back; the list goes on without it
#   {"screen": PANE, "text": TEXT}   the last block on this Claude's screen, from its dot on
# Reads from stdin: {"screens": [PANE, ...]} whose blocks to send, {"chats": [ID, ...]} which conversations to watch, or {"now": 1} for a list.
# It ends with its stdin. It only reads. argv[1]: the agents' process names, with | between them.
import ctypes, glob, json, os, re, select, struct, subprocess, sys, time

AGENTS = set(sys.argv[1].split("|"))
CLAUDE = os.path.join(os.path.expanduser("~"), ".claude")
SESSIONS = os.path.join(CLAUDE, "sessions")
LOOK = 3.0  # tmux is asked this often
SOFT = 10.0  # a change of screens and output times only waits this long
READ = 0.4  # a screen that is read along
LIMIT = 4.0  # for one program: on a busy Mac ps or tmux may hang
BEAT = 10.0  # a line this often in any case: the app sees that the watcher lives
MARK = "tmls-%d-%d " % (os.getpid(), time.time_ns())


class Slow(Exception):
    pass


slow = set()


def run(*argv):
    ran = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        out = ran.communicate(timeout=LIMIT)[0]
    except subprocess.TimeoutExpired:
        # Not waited for: what hangs in the kernel does not end now
        ran.kill()
        if argv[0] not in slow:
            slow.add(argv[0])
            say(slow=argv[0])
        raise Slow
    slow.discard(argv[0])
    return ran.returncode, out.decode(errors="replace")


def say(**what):
    sys.stdout.buffer.write(json.dumps(what).encode() + b"\n")
    sys.stdout.buffer.flush()


class Changes:
    """Linux tells when files change; elsewhere they are looked at every half second."""

    def __init__(self):
        self.fd, self.files = None, {}
        try:
            self.libc = ctypes.CDLL(None)
            fd = self.libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
            self.fd = fd if fd >= 0 else None
        except (AttributeError, OSError):
            pass
        self.watch(SESSIONS, 0x8 | 0x80 | 0x200)  # written, moved in, deleted

    def watch(self, path, what=0x2):  # modified
        if self.fd is not None and path not in self.files.values():
            number = self.libc.inotify_add_watch(self.fd, os.fsencode(path), what)
            if number >= 0:
                self.files[number] = path

    def forget(self, path):
        for number in [n for n, p in self.files.items() if p == path]:
            self.libc.inotify_rm_watch(self.fd, number)
            del self.files[number]

    def read(self):
        """The watched paths something happened to"""
        found, data = set(), b""
        try:
            data = os.read(self.fd, 65536)
        except BlockingIOError:
            pass
        at = 0
        while at < len(data):
            number, mask, _, size = struct.unpack_from("iIII", data, at)
            at += 16 + size
            if number in self.files:
                found.add(self.files[number])
            if mask & 0x8000:  # the file is gone, and the watch with it
                self.files.pop(number, None)
        return found


class Tmux:
    def __init__(self):
        self.windows, self.panes, self.error, self.screens = [], [], None, {}
        self.known, self.known_at, self.no_ps_before = {}, 0, 0

    def look(self, claude):
        code, out = run("tmux", "-u", "list-windows", "-a", "-F",
                        "w #{session_name}:#{session_windows}:#{session_attached}:#{window_activity}", ";",
                        "list-panes", "-a", "-F", "p #{session_name}:#{pane_current_command}:#{pane_tty}:#{pane_id}")
        self.error = out if code else None
        lines = out.splitlines()
        self.windows = [line[2:] for line in lines if line.startswith("w ")]
        found = [line[2:].rsplit(":", 3) for line in lines if line.startswith("p ")]
        self.panes = [(name, self.agent(pane, command, tty), pane)
                      for name, command, tty, pane in (f for f in found if len(f) == 4)]
        # Claude's own file says what it does; the others only have their screen
        wanted = [pane for _, command, pane in self.panes if command in AGENTS
                  and not (command.startswith("claude") and '.%s"' % pane in claude)]
        self.screens = {}
        if wanted:
            argv = ["tmux", "-u"]
            for at, pane in enumerate(wanted):
                # Not the pane's own id: tmux takes %1 for a part of the time
                argv += ["display-message", "-p", "-t", pane, "%s%d #{pane_title}" % (MARK, at), ";",
                         "capture-pane", "-p", "-t", pane, ";"]
            for part in run(*argv[:-1])[1].split(MARK)[1:]:
                at, _, text = part.partition(" ")
                self.screens[wanted[int(at)]] = text.split("\n")[:-1]

    def agent(self, pane, command, tty):
        """The pane's program, or the agent that runs in it under another name such as node"""
        if command in AGENTS:
            return command
        if time.monotonic() - self.known_at > 60:
            self.known, self.known_at = {}, time.monotonic()
        key = (pane, command)
        if key not in self.known:
            self.known[key] = command
            if time.monotonic() < self.no_ps_before:
                return command  # it hung a moment ago: once is enough for all panes
            try:
                rows = [row.split() for row in run("ps", "-e", "-o", "tty=,tpgid=,pgid=,args=")[1].splitlines()]
            except Slow:
                rows, self.no_ps_before = [], time.monotonic() + 30
            for row in rows:
                if len(row) > 3 and row[0] == tty.replace("/dev/", "", 1) and row[1] == row[2]:
                    word = row[3]
                    if re.search(r"(^|/)(node|bun)[^/]*$", word):
                        word = row[4] if len(row) > 4 else ""
                    if os.path.basename(word) in AGENTS:
                        self.known[key] = os.path.basename(word)
                        break
        return self.known[key]


class Claude:
    def __init__(self):
        self.paths, self.ends = {}, {}

    def transcript(self, session):
        path = self.paths.get(session)
        if path is None or not os.path.exists(path):
            if not re.fullmatch(r"[A-Za-z0-9-]+", session):
                return None
            found = glob.glob(os.path.join(CLAUDE, "projects", "*", session + ".jsonl"))
            path = self.paths[session] = found[0] if found else None
        return path

    def end(self, path):
        """Whether its last reply failed, and what its context holds. Reads only what is new."""
        try:
            size = os.stat(path).st_size
            at, failed, usage = self.ends.get(path, (None, False, b""))
            if at is None or size < at:
                at, failed, usage = max(0, size - 300000), False, b""
            if size > at:
                with open(path, "rb") as file:
                    file.seek(at)
                    data = file.read(size - at)
                data = data[:data.rfind(b"\n") + 1]
                for line in data.split(b"\n"):
                    if re.search(rb'[^\\]"type":"assistant"', line):
                        failed = bool(re.search(rb'[^\\]"isApiErrorMessage":true', line))
                        if not failed:
                            usage = b" ".join(re.findall(rb'"model":"[^"]*"|"[a-z_]*input_tokens":[0-9]*', line)[:4])
                self.ends[path] = at + len(data), failed, usage
        except OSError:
            return ""
        return ("failed\n" if failed else "") + ("usage " + usage.decode(errors="replace")).strip() + "\n"

    def files(self):
        text = ""
        for path in sorted(glob.glob(os.path.join(SESSIONS, "*.json"))):
            try:
                os.kill(int(os.path.basename(path)[:-5]), 0)
                with open(path, errors="replace") as file:
                    data = file.read()
            except (OSError, ValueError):
                continue
            text += data + "\n"
            session = re.findall(r'"sessionId":"([^"]*)"', data)
            path = self.transcript(session[-1]) if session else None
            if path:
                text += self.end(path)
        return text


def block(pane):
    """The last block of a Claude's screen: a dot, then lines that are indented"""
    code, out = run("tmux", "-u", "capture-pane", "-p", "-S", "-150", "-t", pane)
    lines = out.splitlines()
    starts = [at for at, line in enumerate(lines) if line[:1] in ("\u25cf", "\u23fa")]
    if code or not starts:
        return ""
    end = starts[-1] + 1
    while end < len(lines) and (not lines[end] or lines[end][0] == " "):
        end += 1
    for line in lines[end:]:
        if line.startswith("\u2500\u2500"):
            break  # the message box
        if re.match(r"[\u276f>]\s*\S", line):
            return ""  # the user wrote since then: it is an old one
    return "\n".join(lines[starts[-1]:end]).rstrip()


def main():
    changes, tmux, claude = Changes(), Tmux(), Claude()
    chats, sizes, orders = [], {}, b""
    screens, blocks, read_at = [], {}, 0
    sent, sent_at, listed_at, look_at, now = None, 0, 0, 0, True
    files, fresh = claude.files(), False
    while True:
        clock = time.monotonic()
        if clock >= look_at or now:
            changes.watch(SESSIONS, 0x8 | 0x80 | 0x200)
            files = claude.files()
            try:
                tmux.look(files)
                fresh = True
            except Slow:
                # No list and no beat: what was sent may be wrong by now
                fresh = False
            look_at = time.monotonic() + LOOK
        # What was done or said, then how it looks
        times = [line.rsplit(":", 1) for line in tmux.windows]
        hard = ([t[0] for t in times], tmux.panes, tmux.error, files)
        soft = (tmux.windows, tmux.screens)
        if not fresh:
            pass
        elif now or sent is None or hard != sent[0] or (soft != sent[1] and clock - listed_at >= SOFT):
            lines = [str(int(time.time()))]
            if tmux.error is not None:
                lines.append("tmux-error " + tmux.error.strip())
            else:
                lines += tmux.windows
                for name, command, pane in tmux.panes:
                    lines.append("tool %s:%s" % (name, command))
                    lines += [">" + line for line in tmux.screens.get(pane, [])]
                lines += ["---", files]
            say(list="\n".join(lines))
            sent, sent_at, listed_at, now = (hard, soft), clock, clock, False
        elif clock - sent_at >= BEAT:
            say(beat=int(time.time()))
            sent_at = clock
        for chat in chats:
            path = claude.transcript(chat)
            if path:
                changes.watch(path)
                try:
                    size = os.stat(path).st_size
                except OSError:
                    continue
                # Also the first time: it may have grown before it was watched
                if sizes.get(chat) != size:
                    say(chat=chat)
                sizes[chat] = size

        if screens and clock >= read_at:
            for pane in screens:
                try:
                    text = block(pane)
                except Slow:
                    break
                if blocks.get(pane) != text:
                    say(screen=pane, text=text)
                    blocks[pane] = text
            read_at = time.monotonic() + READ
        wait = max(0, (min(look_at, read_at) if screens else look_at) - time.monotonic())
        ready = select.select([0] + ([changes.fd] if changes.fd is not None else []), [], [],
                              wait if changes.fd is not None else min(wait, 0.5))[0]
        if 0 in ready:
            data = os.read(0, 65536)
            if not data:
                return
            *lines, orders = (orders + data).split(b"\n")
            for line in lines:
                order = json.loads(line)
                now = now or "now" in order
                if "screens" in order:
                    screens = order["screens"]
                    blocks = {pane: text for pane, text in blocks.items() if pane in screens}
                if "chats" in order:
                    for chat in set(chats) - set(order["chats"]):
                        sizes.pop(chat, None)
                        if claude.paths.get(chat) and changes.fd is not None:
                            changes.forget(claude.paths[chat])
                    chats = order["chats"]
        if changes.fd in ready:
            # Several writes of the same moment are one change
            time.sleep(0.02)
            if SESSIONS in changes.read():
                files = claude.files()
        elif changes.fd is None:
            files = claude.files()


try:
    main()
except (BrokenPipeError, KeyboardInterrupt):
    pass
