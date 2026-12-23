#!/bin/bash
# On a Mac: starts a throwaway sshd and tmux, then runs the UI test in an iPad simulator.
# Screenshots: $TMLS_FOLDER/shots. Needs tmux; the simulator's Rust library must be built.
set -euo pipefail
cd "$(dirname "$0")"
export TMLS_FOLDER=${TMLS_FOLDER:-/tmp/tmls-ui}
port=2222
d=$TMLS_FOLDER
mkdir -p "$d/shots" "$d/tmux"
ssh-keygen -q -t ed25519 -N "" -C "" -f "$d/hostkey"
cat > "$d/sshd_config" <<C
Port $port
ListenAddress 127.0.0.1
HostKey $d/hostkey
PidFile none
UsePAM no
StrictModes no
AuthorizedKeysFile $d/authorized_keys
PasswordAuthentication no
SetEnv TMUX_TMPDIR=$d/tmux PATH=$(dirname "$(command -v tmux)"):/usr/bin:/bin
C
/usr/sbin/sshd -D -f "$d/sshd_config" -E "$d/sshd.log" &
sshd=$!
cat > "$d/demo.sh" <<'C'
clear
for c in 1 2 3 4 5 6; do printf '\033[4%sm   \033[0m\033[3%sm colour %s \033[0m' $c $c $c; done
printf '\n\033[38;2;255;140;0mtrue colour\033[0m \033[1mbold\033[0m \033[3mitalic\033[0m \033[4munderline\033[0m \033[7mreverse\033[0m\n'
printf '╭──────────────────────────╮\n│ wide: 漢字かな 한글 ✓ ● ⏺│\n│ next line, same edge?    │\n╰──────────────────────────╯\n'
PS1='$ ' exec sh
C
export TMUX_TMPDIR=$d/tmux
tmux -u -f /dev/null new-session -d -s demo -x 80 -y 24 "sh $d/demo.sh"
tmux set -g status-right ""
# A connection is a monitor process and its child: only killing both drops it
below() { for p in $(pgrep -P "$1" sshd); do below "$p"; echo "$p"; done; }
( while [ ! -e "$d/drop" ]; do sleep 0.2; done
  kill -KILL $(below $sshd)
  touch "$d/dropped" ) &
drop=$!
trap 'kill $sshd $drop 2>/dev/null || true; tmux kill-server || true' EXIT

defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
export TEST_RUNNER_TMLS_FOLDER=$d TEST_RUNNER_TMLS_PORT=$port TEST_RUNNER_TMLS_USER=$(id -un)
export TEST_RUNNER_TMLS_FINGERPRINT=$(ssh-keygen -lf "$d/hostkey.pub" | cut -d' ' -f2)
name=${SIMULATOR:-iPad Pro 11-inch (M5)}
common=(-project tmls.xcodeproj -scheme tmls -configuration Release -derivedDataPath "$d/build"
  -destination "platform=iOS Simulator,name=$name" -onlyUsePackageVersionsFromResolvedFile
  -skipPackagePluginValidation ARCHS=arm64)
xcodebuild build-for-testing -quiet "${common[@]}"
echo "built after $SECONDS s"
# Not during the build: together they took four times as long
xcrun simctl bootstatus "$name" -b >"$d/boot.log" 2>&1
echo "simulator up after $SECONDS s"
if ! xcodebuild test-without-building "${common[@]}" -resultBundlePath "$d/result.xcresult" \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 600 >"$d/test.log" 2>&1; then
  grep -v "IDETestOperationsObserverDebug" "$d/test.log" | grep -E "error:|Test Case"
  cp "$d/test.log" "$d/shots/"
  exit 1
fi
echo "passed after $SECONDS s"
