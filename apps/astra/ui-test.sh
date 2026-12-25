#!/bin/bash
# On a Mac: starts two throwaway hosts (sshd, tmux and made-up sessions), then runs the UI test in
# an iPad simulator. Screenshots and a recording: $TMLS_FOLDER/shots. Needs tmux and python3; the
# simulator's Rust library must be built.
set -euo pipefail
cd "$(dirname "$0")"
export TMLS_FOLDER=${TMLS_FOLDER:-/tmp/astra-ui}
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
  /usr/sbin/sshd -D -f "$h/sshd_config" -E "$d/sshd.log" &
  pids="${pids:-} $!"
}
# on NAME SESSION COMMAND
on() {
  local host=$1 session=$2
  shift 2
  env -u TMUX TMUX_TMPDIR="$d/$host/tmux" HOME="$d/$host/home" tmux -u -f /dev/null new-session -d -s "$session" -x 90 -y 30 "$@"
}
claude() { on "$1" "$2" "$(command -v python3)" "$fake" "$2" "$3"; }

host desk 2222
desk=$!
host laptop 22222
cat > "$d/demo.sh" <<'C'
clear
for c in 1 2 3 4 5 6; do printf '\033[4%sm   \033[0m\033[3%sm colour %s \033[0m' $c $c $c; done
printf '\n\033[38;2;255;140;0mtrue colour\033[0m \033[1mbold\033[0m \033[3mitalic\033[0m \033[4munderline\033[0m \033[7mreverse\033[0m\n'
printf '╭──────────────────────────╮\n│ wide: 漢字かな 한글 ✓ ● ⏺│\n│ next line, same edge?    │\n╰──────────────────────────╯\n'
PS1='$ ' exec sh
C
day=$d/day
mkdir -p "$day"
now=$(date +%Y-%m-%dT%H:%M:%S%z | sed -E 's/(..)$/:\1/')
block() { echo "{\"schema\": 1, \"updated\": \"$2\", \"stale_after_min\": 75, \"error\": null, \"data\": $3}" > "$day/$1.json"; }
block needs "$now" '{"items": [{"from": "web-shop", "text": "Choose a date format for the invoices", "due": "2027-01-04"},
  {"from": "blog", "text": "Read the draft about maps"}, {"from": "photo-sort", "text": "Pick two photos for the cover"},
  {"from": "garden", "text": "Order seeds"}, {"from": "garden", "text": "Put aside", "hold": true}]}'
block machine "2026-01-02T03:04:05-07:00" '{"services_down": [], "timers": [{"name": "nightly copy", "ok": false, "detail": "The disk was full at 03:10"}, {"name": "clean-up", "ok": true}]}'
block night "$now" '{"jobs": [{"name": "weather-map", "verdict": "done", "result": ["The map is ready, 4 pictures"]}]}'
claude desk api-refactor ask
claude desk search-index work
on desk demo sh "$d/demo.sh"
claude laptop greeting edit
claude laptop notes-cli idle
claude laptop web-page menu
# A connection is a monitor process and its child: only killing both drops it
below() { for p in $(pgrep -P "$1" sshd); do below "$p"; echo "$p"; done; }
( while [ ! -e "$d/drop" ]; do sleep 0.2; done
  kill -KILL $(below $desk)
  touch "$d/dropped" ) &
pids="$pids $!"
trap 'kill $pids 2>/dev/null || true; for h in desk laptop; do TMUX_TMPDIR=$d/$h/tmux tmux kill-server || true; done' EXIT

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
# Check each synthetic session before the test instead of after the EXIT trap.
for h in desk laptop; do
  if [ "$h" = desk ]; then names="api-refactor search-index demo"; else names="greeting notes-cli web-page"; fi
  for session in $names; do
    TMUX_TMPDIR="$d/$h/tmux" tmux has-session -t "=$session" || { echo "Missing fixture: $session"; exit 1; }
  done
  echo "Three fixtures live on $h"
done
(
  while [ ! -e "$d/tour" ]; do sleep 0.2; done
  xcrun simctl io "$name" recordVideo --codec h264 "$d/shots/tour.mp4" >"$d/video.log" 2>&1 &
  video=$!
  for ((tick=0; tick<150; tick++)); do
    if [ -e "$d/tour-end" ]; then break; fi
    sleep 0.2
  done
  kill -INT "$video"
  wait "$video"
) &
recorder=$!
( for look in dark light; do
    while [ ! -e "$d/$look" ]; do sleep 0.2; done
    xcrun simctl ui "$name" appearance $look && touch "$d/$look-set"
  done ) &
pids="$pids $!"
failed=0
xcodebuild test-without-building "${common[@]}" -resultBundlePath "$d/result.xcresult" \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 600 >"$d/test.log" 2>&1 || failed=1
if [ -e "$d/tour" ]; then
  wait "$recorder" || failed=1
else
  kill "$recorder" 2>/dev/null || true
  failed=1
fi
if [ $failed = 1 ]; then
  grep -v "IDETestOperationsObserverDebug" "$d/test.log" | grep -E "error:|Test Case"

  exit 1
fi
(cd "$d/shots" && test -s tour.mp4 && test -s 01-today.png && test -s 02-transcript.png && test -s 03-question.png && test -s *-Board.png && test -s *-Focus.png)
echo "passed after $SECONDS s"
