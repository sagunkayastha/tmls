#!/bin/bash
# On a Mac: starts two throwaway hosts (sshd, tmux and made-up sessions), then runs the UI test in
# an iPad simulator. Screenshots and a recording: $TMLS_FOLDER/shots. Needs tmux and python3; the
# simulator's Rust library must be built.
set -euo pipefail
cd "$(dirname "$0")"
export TMLS_FOLDER=${TMLS_FOLDER:-/tmp/tmls-ui}
d=$TMLS_FOLDER
fake=$PWD/../../crates/mobile-core/tests/fake_claude.py
mkdir -p "$d/shots"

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
  env -u TMUX TMUX_TMPDIR="$d/$1/tmux" HOME="$d/$1/home" tmux -u -f /dev/null new-session -d -s "$2" -x 90 -y 30 "$3"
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
file() { echo "{\"schema\": 1, \"updated\": \"$2\", \"stale_after_min\": 75, \"error\": null, \"data\": {\"items\": [$3]}}" > "$d/$1.json"; }
half() { mkdir -p "$d/$1"; file "$1/$2" "$3" "$4"; }
half shop waiting "$now" '{"title": "Choose a date format for the invoices", "from": "web-shop", "since": "2026-01-02T03:04:05-07:00"},
  {"title": "This one is live too", "session": "api-refactor"}, {"title": "Pick two photos for the cover", "from": "photo-sort"},
  {"title": "Order seeds", "from": "garden"}'
half shop running "$now" ''
half shop failed "$now" '{"title": "nightly copy", "detail": "The disk was full at 03:10"}'
half shop results "$now" '{"title": "weather-map", "detail": "The map is ready, 4 pictures"}'
# Ten long ones: 90 characters in a title, 140 in a detail
long='Compare the two ways to sort the reading list and say which of them the shelf should'
more='The first sorts by year and puts the unread ones last, the second keeps the order in which they came and marks what was read'
half side waiting "$now" "$(for i in 0 1 2 3 4 5 6 7 8 9; do [ $i = 0 ] || printf ', '
  printf '{"title": "%s use %s", "detail": "%s", "from": "book-shelf", "since": "2026-01-0%sT03:04:05-07:00"}' "$long" $i "$more" $((i + 1 > 9 ? 9 : i + 1)); done)"
half side results "2026-01-02T03:04:05-07:00" '{"title": "Reading list", "detail": "Sorted by year"}'
claude desk api-refactor ask
claude desk search-index work
on desk demo "sh $d/demo.sh"
claude laptop greeting edit
claude laptop notes-cli idle
claude laptop web-page menu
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
name=${SIMULATOR:-iPad Pro 11-inch (M5)}
common=(-project tmls.xcodeproj -scheme tmls -configuration Release -derivedDataPath "$d/build"
  -destination "platform=iOS Simulator,name=$name" -onlyUsePackageVersionsFromResolvedFile
  -skipPackagePluginValidation ARCHS=arm64)
xcodebuild build-for-testing -quiet "${common[@]}"
echo "built after $SECONDS s"
# Not during the build: together they took four times as long
xcrun simctl bootstatus "$name" -b >"$d/boot.log" 2>&1
echo "simulator up after $SECONDS s"
xcrun simctl io "$name" recordVideo --codec h264 --force "$d/shots/run.mp4" >"$d/video.log" 2>&1 &
video=$!
# simctl once did nothing for 15 s and more: each try has 10 s, and says in look.log how it went
( n=1
  while true; do
    while [ ! -e "$d/look-$n" ]; do sleep 0.2; done
    look=$(cat "$d/look-$n")
    for try in 1 2 3 4 5 6; do
      xcrun simctl ui "$name" appearance "$look" >>"$d/shots/look.log" 2>&1 &
      one=$!
      for _ in $(seq 50); do kill -0 $one 2>/dev/null || break; sleep 0.2; done
      if kill -0 $one 2>/dev/null; then kill -KILL $one; how=hung; elif wait $one; then how=done; else how=failed; fi
      echo "$SECONDS s: $n $look, try $try: $how" >>"$d/shots/look.log"
      if [ $how = done ]; then touch "$d/look-$n-set"; break; fi
    done
    n=$((n + 1))
  done ) &
pids="$pids $!"
failed=0
xcodebuild test-without-building "${common[@]}" -resultBundlePath "$d/result.xcresult" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 1200 -maximum-test-execution-time-allowance 1200 >"$d/test.log" 2>&1 || failed=1
kill -INT $video && wait $video || true
if [ $failed = 1 ]; then
  grep -v "IDETestOperationsObserverDebug" "$d/test.log" | grep -E "error:|Test Case"
  cp "$d/test.log" "$d/shots/"
  exit 1
fi
echo "passed after $SECONDS s"
