#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
TOGGLES="$TMP/toggles" PROC="$TMP/proc" LOG="$TMP/killed"
mkdir -p "$TOGGLES" "$PROC/41" "$PROC/42"
token='sleepwalker-test-token-1234'
printf '41\t%s\n' "$token" > "$TOGGLES/sleepwalker-inhibit.pid"
printf 'systemd-inhibit\0--what=handle-lid-switch:sleep\0--who=Omarchy Sleepwalker\0--why=Keep working lid closed\0sleep\0infinity\0' > "$PROC/41/cmdline"
printf 'SLEEPWALKER_INHIBIT_TOKEN=%s\0' "$token" > "$PROC/41/environ"
# This process has a similar argument but no ownership token. It must survive.
printf 'systemd-inhibit\0--who=Omarchy Sleepwalker\0sleep\0infinity\0' > "$PROC/42/cmdline"
printf 'SLEEPWALKER_INHIBIT_TOKEN=outside\0' > "$PROC/42/environ"
cat > "$TMP/kill" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$SLEEPWALKER_KILL_LOG"
EOF
chmod +x "$TMP/kill"
SLEEPWALKER_TOGGLES_DIR="$TOGGLES" SLEEPWALKER_PROC_ROOT="$PROC" \
  SLEEPWALKER_KILL_BIN="$TMP/kill" SLEEPWALKER_KILL_LOG="$LOG" \
  "$HERE/bin/omarchy-sleepwalker-inhibit" --reap
[[ "$(cat "$LOG")" == 41 ]]
[[ ! -e "$TOGGLES/sleepwalker-inhibit.pid" ]]
[[ -r "$PROC/42/cmdline" ]]

# Launch and release read the plugin state from HOME. Start with it enabled.
ID=io.github.tymurbogach.sleepwalker
FAKE_HOME="$TMP/home"; CFG="$FAKE_HOME/.config/omarchy"
mkdir -p "$CFG/plugins/$ID"; : > "$CFG/plugins/$ID/manifest.json"
enable_fixture()  { printf '{"bar":{"layout":{"centerEnd":[{"id":"%s"}]}},"plugins":[]}' "$ID" > "$CFG/shell.json"; }
disable_fixture() { printf '{"bar":{"layout":{"centerEnd":[{"id":"omarchy.indicators"}]}},"plugins":[]}' > "$CFG/shell.json"; }
enable_fixture

# Launch tests. A stub systemd-inhibit stands in for logind: `--list` prints a
# held block when $HELD exists, and any other call is logged as a launch.
STUB="$TMP/stub"; mkdir -p "$STUB"
HELD="$TMP/held" LAUNCHES="$TMP/launches"
cat > "$STUB/systemd-inhibit" <<'EOF'
#!/usr/bin/env bash
if [[ ${1:-} == --list ]]; then
  [[ -e $SLEEPWALKER_TEST_HELD ]] && echo 'Omarchy Sleepwalker 1000 user 41 systemd-inhibit sleep:handle-lid-switch Keep working lid closed block'
  exit 0
fi
echo launched >> "$SLEEPWALKER_TEST_LAUNCHES"
EOF
chmod +x "$STUB/systemd-inhibit"
launch() {
  HOME="$FAKE_HOME" PATH="$STUB:$PATH" SLEEPWALKER_TOGGLES_DIR="$TOGGLES" SLEEPWALKER_PROC_ROOT="$PROC" \
    SLEEPWALKER_TEST_HELD="$HELD" SLEEPWALKER_TEST_LAUNCHES="$LAUNCHES" \
    "$HERE/bin/omarchy-sleepwalker-inhibit" "launch-test-token-$1"
}

# A launch that sees a block already held must not start a second one.
: > "$HELD"
launch held
[[ ! -e "$LAUNCHES" ]]

# Two launchers can pass their own "is a block held?" check together. The
# second one must wait for the first, then see its block and start nothing.
rm -f "$HELD"
mkdir -p "$TOGGLES"
flock "$TOGGLES" sleep 1 &
holder=$!
sleep 0.3
start=$(date +%s%N)
( sleep 0.5; : > "$HELD" ) &
launch waits || true   # the stub starts no real process, so only the timing and the launch log matter
elapsed=$(( ($(date +%s%N) - start) / 1000000 ))
wait "$holder"
(( elapsed >= 600 ))
[[ ! -e "$LAUNCHES" ]]

# Release tests. A reload keeps the block. A disable or a removal reaps it and
# starts the stock suspend lock again. Toggle files always survive.
SYSTEMCTL_LOG="$TMP/systemctl"
printf '#!/usr/bin/env bash\necho "$*" >> "$SLEEPWALKER_TEST_SYSTEMCTL"\n' > "$STUB/systemctl"
chmod +x "$STUB/systemctl"
release() {
  rm -f "$LOG" "$SYSTEMCTL_LOG"
  printf '41\t%s\n' "$token" > "$TOGGLES/sleepwalker-inhibit.pid"
  : > "$TOGGLES/lock-off"
  # Run the script from memory, like the Service does after the checkout is gone.
  HOME="$FAKE_HOME" PATH="$STUB:$PATH" SLEEPWALKER_RELEASE_DELAY=0 \
    SLEEPWALKER_TOGGLES_DIR="$TOGGLES" SLEEPWALKER_PROC_ROOT="$PROC" \
    SLEEPWALKER_KILL_BIN="$TMP/kill" SLEEPWALKER_KILL_LOG="$LOG" \
    SLEEPWALKER_TEST_SYSTEMCTL="$SYSTEMCTL_LOG" \
    bash -c "$(cat "$HERE/bin/omarchy-sleepwalker-inhibit")" omarchy-sleepwalker-inhibit --release-if-disabled
  [[ -e "$TOGGLES/lock-off" ]]
}
kept()     { [[ ! -e $LOG && ! -e $SYSTEMCTL_LOG && -e "$TOGGLES/sleepwalker-inhibit.pid" ]]; }
released() {
  [[ "$(cat "$LOG")" == 41 && ! -e "$TOGGLES/sleepwalker-inhibit.pid" ]]
  [[ "$(cat "$SYSTEMCTL_LOG")" == '--user start omarchy-sleep-lock.service' ]]
}

enable_fixture
release; kept
printf 'not json' > "$CFG/shell.json"
release; kept
disable_fixture
release; released
printf '{"bar":{"layout":{"centerEnd":[{"id":"%s"}]}}}' "$ID" > "$CFG/shell.json"
rm -f "$CFG/plugins/$ID/manifest.json"
release; released
: > "$CFG/plugins/$ID/manifest.json"

# A disabled plugin starts no inhibitor, even for a late launch.
rm -f "$HELD" "$LAUNCHES"
disable_fixture
launch late-launch
[[ ! -e "$LAUNCHES" ]]

# Cleanup that races a launch must wait for the lock, then reap the inhibitor
# whose PID record the launcher commits while it still holds that lock.
rm -f "$LOG" "$TOGGLES/sleepwalker-inhibit.pid"
flock "$TOGGLES" bash -c 'sleep 1; printf "41\t%s\n" "$1" > "$2"' _ "$token" "$TOGGLES/sleepwalker-inhibit.pid" &
holder=$!
sleep 0.3
HOME="$FAKE_HOME" PATH="$STUB:$PATH" SLEEPWALKER_RELEASE_DELAY=0 \
  SLEEPWALKER_TOGGLES_DIR="$TOGGLES" SLEEPWALKER_PROC_ROOT="$PROC" \
  SLEEPWALKER_KILL_BIN="$TMP/kill" SLEEPWALKER_KILL_LOG="$LOG" \
  SLEEPWALKER_TEST_SYSTEMCTL="$SYSTEMCTL_LOG" \
  "$HERE/bin/omarchy-sleepwalker-inhibit" --release-if-disabled
wait "$holder"
[[ "$(cat "$LOG")" == 41 && ! -e "$TOGGLES/sleepwalker-inhibit.pid" ]]

# The launcher itself holds the lock until its start attempt ends.
enable_fixture
rm -f "$LAUNCHES"
launch holds-lock 2>/dev/null &   # no real process appears, so it waits about 2 s
launcher=$!
sleep 0.5
if flock -n "$TOGGLES" true; then echo 'launcher does not hold the lock' >&2; exit 1; fi
wait "$launcher" || true
[[ -e "$LAUNCHES" ]]
flock -n "$TOGGLES" true
echo 'reap tests passed'
