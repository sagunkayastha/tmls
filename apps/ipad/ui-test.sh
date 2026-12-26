#!/bin/bash
# On a Mac, in two steps that may run on two Macs:
#   ui-test.sh build            the app and its tests into $TMLS_FOLDER/products; needs the
#                               simulator's Rust library
#   ui-test.sh Start            starts two throwaway hosts (sshd, tmux and made-up sessions), then
#                               runs one part in an iPad simulator. Pictures and a recording:
#                               $TMLS_FOLDER/shots. Needs tmux and python3
# The parts are the test… functions of LookTests.swift; each has hosts and a first start of its own,
# so give each a new $TMLS_FOLDER and a simulator without the app.
set -euo pipefail
cd "$(dirname "$0")"
export TMLS_FOLDER=${TMLS_FOLDER:-/tmp/tmls-ui}
d=$TMLS_FOLDER
fake=$PWD/../../crates/mobile-core/tests/fake_claude.py
name=${SIMULATOR:-iPad Pro 11-inch (M5)}
target="platform=iOS Simulator,name=$name"
part=${1:?build or the name of a part}
mkdir -p "$d/shots"

if [ "$part" = build ]; then
  xcodebuild build-for-testing -quiet -project tmls.xcodeproj -scheme tmls -configuration Release \
    -derivedDataPath "$d/build" -destination "generic/platform=iOS Simulator" \
    -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation ARCHS=arm64
  mkdir -p "$d/products"
  cp -R "$d/build/Build/Products/" "$d/products/"
  plutil -p "$d"/products/*.xctestrun | grep -E "ScreenCapture|SystemAttachment" || true
  echo "built after $SECONDS s"
  exit
fi
tests=$(ls "$d"/products/*.xctestrun)
# A name without a test would pass with nothing run
grep -q "func test$part()" tmlsUITests/LookTests.swift || { echo "no part $part"; exit 2; }

# host NAME PORT: an sshd whose tmux server and home folder are its own
host() {
  local h=$d/$1
  mkdir -p "$h/tmux" "$h/home"
  ssh-keygen -q -t ed25519 -N "" -C "" -f "$h/hostkey"
  cat > "$h/sshd_config" <<C
Port $2
ListenAddress 127.0.0.1
HostKey $h/hostkey
PidFile none
UsePAM no
StrictModes no
AuthorizedKeysFile $d/authorized_keys
PasswordAuthentication no
SetEnv TMUX_TMPDIR=$h/tmux HOME=$h/home PATH=$(dirname "$(command -v tmux)"):/usr/bin:/bin
C
  serve "$1"
}
serve() {
  /usr/sbin/sshd -D -f "$d/$1/sshd_config" -E "$d/sshd.log" &
  pids="${pids:-} $!"
}
# on NAME SESSION COMMAND
on() {
  env -u TMUX TMUX_TMPDIR="$d/$1/tmux" HOME="$d/$1/home" tmux -u -f /dev/null new-session -d -s "$2" -c "$d/$1/home" -x 90 -y 30 "$3"
}
claude() { on "$1" "$2" "exec python3 '$fake' $2 $3"; }

host desk 2222
desk=$!
host laptop 22222
laptop=$!
cat > "$d/demo.sh" <<'C'
clear
for c in 1 2 3 4 5 6; do printf '\033[4%sm   \033[0m\033[3%sm colour %s \033[0m' $c $c $c; done
printf '\n\033[38;2;255;140;0mtrue colour\033[0m \033[1mbold\033[0m \033[3mitalic\033[0m \033[4munderline\033[0m \033[7mreverse\033[0m\n'
printf '╭──────────────────────────╮\n│ wide: 漢字かな 한글 ✓ ● ⏺│\n│ next line, same edge?    │\n╰──────────────────────────╯\n'
PS1='$ ' exec sh
C
# The files of the two halves; the second half has one old file and two missing ones
now=$(date +%Y-%m-%dT%H:%M:%S%z | sed -E 's/(..)$/:\1/')
file() { echo "{\"schema\": 1, \"updated\": \"$2\", \"stale_after_min\": 75, \"error\": null, \"data\": {\"items\": [$3]${4:+, \"total\": $4}}}" > "$d/$1.json"; }
half() { mkdir -p "$d/$1"; file "$1/$2" "$3" "$4" "${5:-}"; }
half shop waiting "$now" '{"title": "Choose a date format for the invoices", "from": "web-shop", "since": "2026-01-02T03:04:05-07:00"},
  {"title": "api-refactor", "session": "api-refactor"}, {"title": "Name the new table", "session": "api-refactor"}, {"title": "Pick two photos for the cover", "from": "photo-sort"},
  {"title": "Order seeds", "from": "garden"}'
half shop running "$now" ''
half shop failed "$now" '{"title": "nightly copy", "detail": "The disk was full at 03:10"}'
half shop results "$now" '{"title": "weather-map", "detail": "The map is ready, 4 pictures"}'
# Ten long ones: 90 characters in a title, 140 in a detail
long='Compare the two ways to sort the reading list and say which of them the shelf should'
more='The first sorts by year and puts the unread ones last, the second keeps the order in which they came and marks what was read'
half side waiting "$now" "$(for i in 0 1 2 3 4 5 6 7 8 9; do [ $i = 0 ] || printf ', '
  printf '{"title": "%s use %s", "detail": "%s", "from": "book-shelf", "since": "2026-01-0%sT03:04:05-07:00"}' "$long" $i "$more" $((i + 1 > 9 ? 9 : i + 1)); done)"
half side results "2026-01-02T03:04:05-07:00" '{"title": "Reading list", "detail": "Sorted by year"}' 4
# The files it names, in the folder it is in: a page, a drawing, code
( cd "$d/desk/home"
  mkdir -p projects/shop
  printf '# Payments\n\nA table of their own, in **two steps**:\n\n1. Move the columns, see `014_payments.sql`\n2. Change the two queries\n\n| Column | Type | Moves |\n|---|---|---|\n| amount | `numeric` | **yes** |\n| note | text | no |\n' > plan.md
  printf -- '-- One row for each payment\ncreate table payments (\n  order_id bigint references orders(id),\n  note text default '"'none'"'\n);\n' > 014_payments.sql
  python3 - <<'C'
import struct, zlib
w, h = 640, 400
rows = b"".join(b"\0" + b"".join(bytes((70, 130, 200)) if (x // 80) % 2 and h - y < 60 + x // 2 else b"\xf4\xf4\xf6" for x in range(w)) for y in range(h))
part = lambda name, data: struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))
open("chart.png", "wb").write(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b""))
C
)
claude desk api-refactor ask
claude desk search-index work
on desk demo "sh $d/demo.sh"
claude laptop greeting edit
claude laptop notes-cli idle
claude laptop web-page menu
# Its chat is only for this part
[ "$part" != Tables ] || claude desk garden tables
[ "$part" != Times ] || claude desk garden times
# More than fit on the screen
[ "$part" != List ] || for s in orchard quarry tulips willow; do claude laptop $s idle; done
if [ "$part" = Link ] || [ "$part" = Away ]; then
  mkdir -p "$d/page"
  echo '<!doctype html><meta name="viewport" content="width=device-width"><h1><a href="tmls://session/laptop/greeting">greeting</a></h1>' >"$d/page/links.html"
  python3 -m http.server 8099 --bind 127.0.0.1 --directory "$d/page" >"$d/page.log" 2>&1 &
  pids="$pids $!"
fi
case $part in Film|Motion|Upright|Places|Keyboard) claude desk library long ;; esac
# A connection is a monitor process and its child: only killing both drops it
below() { for p in $(pgrep -P "$1" sshd); do below "$p"; echo "$p"; done; }
( while [ ! -e "$d/drop" ]; do sleep 0.2; done
  kill -KILL $(below $desk)
  touch "$d/dropped" ) &
pids="$pids $!"
( while [ ! -e "$d/away" ]; do sleep 0.2; done
  kill -KILL $laptop $(below $laptop)
  touch "$d/away-done"
  while [ ! -e "$d/back" ]; do sleep 0.2; done
  serve laptop
  echo $! > "$d/laptop.pid"
  touch "$d/back-done" ) &
pids="$pids $!"
trap '[ ! -e "$d/laptop.pid" ] || kill $(cat "$d/laptop.pid") || true; kill $pids 2>/dev/null || true; for h in desk laptop; do TMUX_TMPDIR=$d/$h/tmux tmux kill-server || true; done' EXIT

defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
export TEST_RUNNER_TMLS_FOLDER=$d TEST_RUNNER_TMLS_USER=$(id -un)
export TEST_RUNNER_TMLS_DESK=$(ssh-keygen -lf "$d/desk/hostkey.pub" | cut -d' ' -f2)
export TEST_RUNNER_TMLS_LAPTOP=$(ssh-keygen -lf "$d/laptop/hostkey.pub" | cut -d' ' -f2)
xcrun simctl bootstatus "$name" -b >"$d/boot.log" 2>&1
echo "simulator up after $SECONDS s"
if [ "$part" = Film ] || [ "$part" = Places ] || [ "$part" = Keyboard ] || [ "$part" = Motion ] || [ "$part" = Upright ]; then
  # No recording of it all: it would cost the short ones their frames
  video=
  ( films=0
    while true; do
      if [ -e "$d/film-on" ]; then
        film=$(cat "$d/film-on"); mv "$d/film-on" "$d/film-on-$films"
        xcrun simctl io "$name" recordVideo --codec h264 --force "$d/shots/film-$film.mp4" >"$d/film.log" 2>&1 &
        one=$!
        for _ in $(seq 100); do grep -q "Recording started" "$d/film.log" && break; sleep 0.1; done
        echo "on $film" >"$d/film-state"
        while [ ! -e "$d/film-off" ]; do sleep 0.1; done
        mv "$d/film-off" "$d/film-off-$films"
        kill -INT $one; wait $one || true
        echo "off $film" >"$d/film-state"
        films=$((films + 1))
      fi
      sleep 0.1
    done ) &
  pids="${pids:-} $!"
else
  xcrun simctl io "$name" recordVideo --codec h264 --force "$d/shots/run.mp4" >"$d/video.log" 2>&1 &
  video=$!
fi
# simctl once did nothing for 15 s and more: each try has 10 s, and says in look.log how it went
( n=1
  while true; do
    while [ ! -e "$d/look-$n" ]; do sleep 0.2; done
    look=$(cat "$d/look-$n")
    # "size-" and a text size, or light or dark
    case $look in size-*) what="content_size ${look#size-}" ;; *) what="appearance $look" ;; esac
    for try in 1 2 3 4 5 6; do
      xcrun simctl ui "$name" $what >>"$d/shots/look.log" 2>&1 &
      one=$!
      for _ in $(seq 50); do kill -0 $one 2>/dev/null || break; sleep 0.2; done
      if kill -0 $one 2>/dev/null; then kill -KILL $one; how=hung; elif wait $one; then how=done; else how=failed; fi
      echo "$SECONDS s: $n $look, try $try: $how" >>"$d/shots/look.log"
      if [ $how = done ]; then touch "$d/look-$n-set"; break; fi
    done
    n=$((n + 1))
  done ) &
pids="$pids $!"
# The messages the app holds, each time they change: whether one is missing or only not drawn
( old=
  while true; do
    f=$(xcrun simctl get_app_container "$name" dev.tmls.ipad data 2>/dev/null)/Library/Application\ Support/outbox.json || true
    new=$(cat "$f" 2>/dev/null) || true
    [ "$new" = "$old" ] || echo "$(date +%T) $new" >>"$d/shots/outbox.txt"
    old=$new
    sleep 2
  done ) &
pids="$pids $!"
# Whether this Mac's own programs hang, as the app's watcher would find them: one line for each
# that took 2 s and more, and one at the end of each minute
( export TMUX_TMPDIR=$d/desk/tmux
  timed() {
    local from=$(date +%s) one
    "$@" >/dev/null 2>&1 & one=$!
    for _ in $(seq 300); do kill -0 $one 2>/dev/null || break; sleep 0.1; done
    if kill -0 $one 2>/dev/null; then kill -KILL $one; echo "$(date +%T) $1 HUNG 30 s"
    elif [ $(($(date +%s) - from)) -ge 2 ]; then echo "$(date +%T) $1 took $(($(date +%s) - from)) s"; fi
  }
  while true; do
    for _ in $(seq 20); do timed ps -e -o tty=,tpgid=,pgid=,args=; timed tmux list-panes -a; timed python3 -c 1; sleep 2; done
    echo "$(date +%T) looked, load $(sysctl -n vm.loadavg)"
  done >>"$d/shots/slow.txt" 2>&1 ) &
pids="$pids $!"
failed=0
# Diagnostics and Xcode's own recording cost minutes; our pictures, recording and log are enough
xcodebuild test-without-building -xctestrun "$tests" -destination "$target" -only-testing "tmlsUITests/LookTests/test$part" \
  -resultBundlePath "$d/result.xcresult" -collect-test-diagnostics never -parallel-testing-enabled NO \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 900 -maximum-test-execution-time-allowance 900 >"$d/test.log" 2>&1 &
tests_run=$!
# The job itself has 25 minutes, and what it has not handed over by then is lost
( sleep 1080; echo "stopped after 18 minutes" >>"$d/shots/stopped.txt"; kill -INT $tests_run; sleep 20; kill -KILL $tests_run ) >/dev/null 2>&1 &
pids="$pids $!"
wait $tests_run || failed=1
grep -E "Running tests|Test Suite 'LookTests' started" "$d/test.log" || true
[ -z "$video" ] || { kill -INT $video && wait $video; } || true
echo "tests over after $SECONDS s"
# Reports of the app only, which holds made-up data here
sleep 5
find "$HOME/Library/Logs/DiagnosticReports" -name 'tmls*.ips' -exec cp {} "$d/shots/" \; 2>/dev/null || true
if [ $failed = 1 ]; then
  grep -v "IDETestOperationsObserverDebug" "$d/test.log" | grep -E "error:|Test Case"
  cp "$d/test.log" "$d/shots/"
  # What the hosts really hold, to tell a fault of the app from one of the list
  for h in desk laptop; do
    echo "== $h"
    TMUX_TMPDIR=$d/$h/tmux tmux list-panes -a -F '#{session_name} #{session_created} #{pane_current_command} #{pane_dead}' || true
  done >"$d/shots/hosts.txt" 2>&1
  { date +%s; ps -A -o pid,ppid,etime,stat,args | grep -E "[w]atch|[t]mux|[p]ython|[p]s -e|sshd:" | cut -c1-150; echo; tail -80 "$d/sshd.log"; } >>"$d/shots/hosts.txt" 2>&1 || true
  exit 1
fi
grep -q "Executed 1 test, with 0 failures" "$d/test.log" || { echo "not exactly one test"; cp "$d/test.log" "$d/shots/"; exit 1; }
echo "$part passed after $SECONDS s"
