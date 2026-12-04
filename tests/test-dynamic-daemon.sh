#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
OMASAVER_BIN="$REPO_ROOT/bin/omasaver"

TMP_ROOT=$(mktemp -d)
VICTIM_PIDS=()

cleanup() {
  for vp in "${VICTIM_PIDS[@]:-}"; do
    kill -KILL "$vp" 2>/dev/null || true
  done
  for pid_dir in /proc/[0-9]*; do
    local p="${pid_dir##*/}"
    [ -r "$pid_dir/cmdline" ] || continue
    if tr '\0' ' ' < "$pid_dir/cmdline" 2>/dev/null | grep -qF "$TMP_ROOT"; then
      kill -KILL "$p" 2>/dev/null || true
    fi
  done
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

proc_is_live() {
  local pid="$1"
  kill -0 "$pid" 2>/dev/null || return 1
  local line after
  line=$(cat "/proc/$pid/stat" 2>/dev/null) || return 1
  after="${line##*") "}"
  local -a f=()
  read -r -a f <<< "$after"
  [ "${f[0]:-}" != "Z" ] && [ "${f[0]:-}" != "X" ]
}

assert_alive() {
  local pid="$1" msg="$2"
  proc_is_live "$pid" || fail "$msg (PID $pid unexpectedly terminated)"
}

assert_dead() {
  local pid="$1" msg="$2"
  if proc_is_live "$pid"; then
    fail "$msg (PID $pid is still running)"
  fi
}

assert_contains() {
  local haystack="$1" needle="$2" msg="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    fail "$msg (expected '$needle' in '$haystack')"
  fi
}

read_proc_starttime() {
  local pid="$1"
  local line after
  line=$(cat "/proc/$pid/stat")
  after="${line##*") "}"
  local -a f=()
  read -r -a f <<< "$after"
  printf '%s\n' "${f[19]}"
}

VICTIM_PID=""

spawn_victim() {
  sleep 120 </dev/null >/dev/null 2>&1 &
  VICTIM_PID=$!
  VICTIM_PIDS+=("$VICTIM_PID")
}

new_sandbox() {
  local name="$1"
  local box="$TMP_ROOT/$name"
  mkdir -p -m 0700 "$box/home" "$box/xdg"
  printf '%s\n' "$box"
}

echo "[1/11] Normal clock daemon lifecycle in private 0700 XDG_RUNTIME_DIR..."
box1=$(new_sandbox "normal")
out=$(HOME="$box1/home" XDG_RUNTIME_DIR="$box1/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock)
assert_contains "$out" "Live clock daemon started" "clock should start cleanly"

state_dir="$box1/xdg/omasaver"
state_file="$state_dir/dynamic.state"
[ -d "$state_dir" ] || fail "runtime subdir not created"
[ "$(stat -c '%a' "$state_dir")" = "700" ] || fail "runtime subdir mode must be 700"
[ -f "$state_file" ] || fail "dynamic.state not created"
[ "$(stat -c '%a' "$state_file")" = "600" ] || fail "dynamic.state mode must be 600"

daemon_pid=$(sed -n 's/^pid=//p' "$state_file")
daemon_token=$(sed -n 's/^token=//p' "$state_file")
daemon_st=$(sed -n 's/^starttime=//p' "$state_file")
[ -n "$daemon_pid" ] && [ -n "$daemon_token" ] && [ -n "$daemon_st" ] || fail "missing state fields"
assert_alive "$daemon_pid" "clock daemon should be alive"

status_out=$(HOME="$box1/home" XDG_RUNTIME_DIR="$box1/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic status)
assert_contains "$status_out" "Dynamic mode active: clock (PID: $daemon_pid)" "status should show active clock"

HOME="$box1/home" XDG_RUNTIME_DIR="$box1/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null
sleep 0.15
assert_dead "$daemon_pid" "dynamic stop should terminate real daemon"
[ ! -e "$state_file" ] || fail "state file should be cleaned on stop"

# Verify set + quote handling stops live daemon cleanly
HOME="$box1/home" XDG_RUNTIME_DIR="$box1/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock >/dev/null
dpid2=$(sed -n 's/^pid=//p' "$state_file")
assert_alive "$dpid2" "second clock daemon should run"
HOME="$box1/home" XDG_RUNTIME_DIR="$box1/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" set "NIHAL'S" >/dev/null
sleep 0.15
assert_dead "$dpid2" "omasaver set should stop running clock daemon"
[ -f "$box1/home/.config/omarchy/branding/screensaver.txt" ] || fail "branding file should be generated"

echo "[2/11] Untrusted/missing XDG_RUNTIME_DIR falls back safely without using /tmp..."
box2=$(new_sandbox "fallback")
mkdir -p -m 0777 "$box2/bad_xdg"
ln -s "$box2/bad_xdg" "$box2/link_xdg"

# Unset XDG_RUNTIME_DIR -> ~/.local/state/omasaver
HOME="$box2/home" XDG_RUNTIME_DIR="" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock >/dev/null
fb_state="$box2/home/.local/state/omasaver/dynamic.state"
[ -f "$fb_state" ] || fail "unset XDG_RUNTIME_DIR should fall back to ~/.local/state/omasaver"
[ "$(stat -c '%a' "$box2/home/.local/state/omasaver")" = "700" ] || fail "fallback dir must be mode 700"
HOME="$box2/home" XDG_RUNTIME_DIR="" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null

# World-writable XDG_RUNTIME_DIR -> rejected, uses ~/.local/state/omasaver
HOME="$box2/home" XDG_RUNTIME_DIR="$box2/bad_xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock >/dev/null
[ ! -e "$box2/bad_xdg/omasaver" ] || fail "world-writable XDG_RUNTIME_DIR must not be used"
[ -f "$fb_state" ] || fail "world-writable XDG_RUNTIME_DIR must fall back to ~/.local/state/omasaver"
HOME="$box2/home" XDG_RUNTIME_DIR="$box2/bad_xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" reset >/dev/null
[ ! -e "$fb_state" ] || fail "reset should clean fallback state"

# Symlink XDG_RUNTIME_DIR -> rejected
HOME="$box2/home" XDG_RUNTIME_DIR="$box2/link_xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock >/dev/null
[ -f "$fb_state" ] || fail "symlink XDG_RUNTIME_DIR must fall back safely"
HOME="$box2/home" XDG_RUNTIME_DIR="$box2/link_xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null

# Real /tmp as XDG_RUNTIME_DIR -> rejected (foreign owner + sticky 1777)
HOME="$box2/home" XDG_RUNTIME_DIR="/tmp" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock >/dev/null
[ -f "$fb_state" ] || fail "/tmp as XDG_RUNTIME_DIR must fall back to private runtime dir"
HOME="$box2/home" XDG_RUNTIME_DIR="/tmp" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null

echo "[3/11] Regression: attacker-controlled/untrusted state cannot kill victim process..."
spawn_victim
victim_pid="$VICTIM_PID"
victim_st=$(read_proc_starttime "$victim_pid")

# 3a: Attacker plants bad permissions + symlink + pre-populated XDG state pointing to victim
box3=$(new_sandbox "attacker")
mkdir -p -m 0777 "$box3/shared_xdg/omasaver"
printf 'pid=%s\nmode=clock\nstarttime=%s\ntoken=attackertoken123456\n' \
  "$victim_pid" "$victim_st" > "$box3/shared_xdg/omasaver/dynamic.state"
chmod 0666 "$box3/shared_xdg/omasaver/dynamic.state"

HOME="$box3/home" XDG_RUNTIME_DIR="$box3/shared_xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic status >/dev/null
HOME="$box3/home" XDG_RUNTIME_DIR="$box3/shared_xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null
HOME="$box3/home" XDG_RUNTIME_DIR="$box3/shared_xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" set "SAFE" >/dev/null
HOME="$box3/home" XDG_RUNTIME_DIR="$box3/shared_xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" reset >/dev/null
assert_alive "$victim_pid" "victim must survive untrusted shared XDG state"

# 3b: Permissive 0666 state file inside private XDG dir pointing to victim
mkdir -p -m 0700 "$box3/xdg/omasaver"
printf 'pid=%s\nmode=clock\nstarttime=%s\ntoken=attackertoken123456\n' \
  "$victim_pid" "$victim_st" > "$box3/xdg/omasaver/dynamic.state"
chmod 0666 "$box3/xdg/omasaver/dynamic.state"
HOME="$box3/home" XDG_RUNTIME_DIR="$box3/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null
assert_alive "$victim_pid" "victim must survive permissive dynamic.state"

# 3c: Symlinked dynamic.state pointing to a victim target
printf 'pid=%s\nmode=clock\nstarttime=%s\ntoken=attackertoken123456\n' \
  "$victim_pid" "$victim_st" > "$box3/target_secret"
chmod 0600 "$box3/target_secret"
ln -sf "$box3/target_secret" "$box3/xdg/omasaver/dynamic.state"
HOME="$box3/home" XDG_RUNTIME_DIR="$box3/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null
assert_alive "$victim_pid" "victim must survive symlinked dynamic.state"
[ -f "$box3/target_secret" ] || fail "symlink target must not be deleted"

# 3d: Foreign-owned runtime dir or foreign-owned state file (UID != current UID via stat shim)
box3d=$(new_sandbox "foreign")
mkdir -p -m 0700 "$box3d/xdg/omasaver" "$box3d/shim"
foreign_state="$box3d/xdg/omasaver/dynamic.state"
printf 'pid=%s\nmode=clock\nstarttime=%s\ntoken=attackertoken123456\n' \
  "$victim_pid" "$victim_st" > "$foreign_state"
chmod 0600 "$foreign_state"
REAL_STAT=$(command -v stat)
cat > "$box3d/shim/stat" << SHIM_EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "-c" ] && [ "\${2:-}" = "%u" ] && [ "\${3:-}" = "$foreign_state" ]; then
  echo 99999
  exit 0
fi
exec "$REAL_STAT" "\$@"
SHIM_EOF
chmod +x "$box3d/shim/stat"

st_foreign=$(PATH="$box3d/shim:$PATH" HOME="$box3d/home" XDG_RUNTIME_DIR="$box3d/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic status)
assert_contains "$st_foreign" "untrusted" "foreign-owned state must be rejected"
PATH="$box3d/shim:$PATH" HOME="$box3d/home" XDG_RUNTIME_DIR="$box3d/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null
PATH="$box3d/shim:$PATH" HOME="$box3d/home" XDG_RUNTIME_DIR="$box3d/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" set "SAFE" >/dev/null
assert_alive "$victim_pid" "victim must survive foreign-owned dynamic.state"
[ -f "$foreign_state" ] || fail "foreign-owned state file must not be removed by non-owner"

echo "[4/11] Regression: stale PID reuse (wrong start time and wrong daemon identity)..."
box4=$(new_sandbox "stale")
mkdir -p -m 0700 "$box4/xdg/omasaver"
stale_state="$box4/xdg/omasaver/dynamic.state"

# 4a: Reused PID with outdated starttime
printf 'pid=%s\nmode=clock\nstarttime=1\ntoken=staleoldtoken12345678\n' \
  "$victim_pid" > "$stale_state"
chmod 0600 "$stale_state"
st_out=$(HOME="$box4/home" XDG_RUNTIME_DIR="$box4/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic status)
assert_contains "$st_out" "no longer running" "mismatched start time must not appear active"
[ ! -e "$stale_state" ] || fail "stale state with wrong start time should be cleared"
assert_alive "$victim_pid" "victim must survive stale PID with wrong start time"

# 4b: Reused PID where start time even matches victim's starttime, but cmdline/token belongs to victim (sleep)
printf 'pid=%s\nmode=clock\nstarttime=%s\ntoken=staleoldtoken12345678\n' \
  "$victim_pid" "$victim_st" > "$stale_state"
chmod 0600 "$stale_state"
HOME="$box4/home" XDG_RUNTIME_DIR="$box4/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null
assert_alive "$victim_pid" "victim must survive PID reuse with wrong daemon identity"
[ ! -e "$stale_state" ] || fail "stale state with wrong daemon identity should be cleared"

printf 'pid=%s\nmode=clock\nstarttime=%s\ntoken=staleoldtoken12345678\n' \
  "$victim_pid" "$victim_st" > "$stale_state"
chmod 0600 "$stale_state"
HOME="$box4/home" XDG_RUNTIME_DIR="$box4/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" set "CLEAN" >/dev/null
assert_alive "$victim_pid" "victim must survive omasaver set after PID reuse"

printf 'pid=%s\nmode=clock\nstarttime=%s\ntoken=staleoldtoken12345678\n' \
  "$victim_pid" "$victim_st" > "$stale_state"
chmod 0600 "$stale_state"
HOME="$box4/home" XDG_RUNTIME_DIR="$box4/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" reset >/dev/null
assert_alive "$victim_pid" "victim must survive omasaver reset after PID reuse"

echo "[5/11] Ensure real daemon still works alongside live unrelated processes..."
HOME="$box4/home" XDG_RUNTIME_DIR="$box4/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock >/dev/null
real_pid=$(sed -n 's/^pid=//p' "$stale_state")
assert_alive "$real_pid" "real daemon must run"
HOME="$box4/home" XDG_RUNTIME_DIR="$box4/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null
sleep 0.15
assert_dead "$real_pid" "real daemon must stop cleanly"
assert_alive "$victim_pid" "victim process must remain untouched"

count_live_daemons_for_state() {
  local target_state="$1"
  local count=0 pid_dir pid
  for pid_dir in /proc/[0-9]*; do
    pid="${pid_dir##*/}"
    proc_is_live "$pid" || continue
    [ -r "$pid_dir/cmdline" ] || continue
    local -a args=()
    mapfile -d '' -t args < "$pid_dir/cmdline" 2>/dev/null || continue
    local i n=${#args[@]}
    for (( i = 0; i + 3 < n; i++ )); do
      if [ "${args[$i]}" = "__daemon" ] && [ "${args[$((i + 3))]}" = "$target_state" ]; then
        count=$(( count + 1 ))
        break
      fi
    done
  done
  printf '%s\n' "$count"
}

echo "[6/11] Regression: overlapping concurrent clock starts leave exactly one tracked daemon..."
box6=$(new_sandbox "overlap")
ov_state="$box6/xdg/omasaver/dynamic.state"
ov_pids=()
for _ in 1 2 3 4 5; do
  (HOME="$box6/home" XDG_RUNTIME_DIR="$box6/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock >/dev/null) &
  ov_pids+=($!)
done
for jp in "${ov_pids[@]}"; do
  wait "$jp"
done

[ -f "$ov_state" ] || fail "dynamic.state missing after concurrent starts"
live_cnt=$(count_live_daemons_for_state "$ov_state")
[ "$live_cnt" = "1" ] || fail "expected exactly 1 live daemon after concurrent starts, found $live_cnt"
winner_pid=$(sed -n 's/^pid=//p' "$ov_state")
assert_alive "$winner_pid" "winning concurrent daemon should be alive"

HOME="$box6/home" XDG_RUNTIME_DIR="$box6/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" reset >/dev/null
sleep 0.15
live_after_reset=$(count_live_daemons_for_state "$ov_state")
[ "$live_after_reset" = "0" ] || fail "expected 0 live daemons after reset, found $live_after_reset"
assert_dead "$winner_pid" "winning daemon must be stopped on reset"

echo "[7/11] Regression: failed state write cleans up daemon and leaves no detached worker..."
box7=$(new_sandbox "failwrite")
mkdir -p -m 0700 "$box7/shim" "$box7/xdg/omasaver" "$box7/home/.config/omarchy/branding"
fw_state="$box7/xdg/omasaver/dynamic.state"
fw_branding="$box7/home/.config/omarchy/branding/screensaver.txt"
printf 'KEEPME\n' > "$fw_branding"
REAL_MV=$(command -v mv)
cat > "$box7/shim/mv" << MV_SHIM_EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\$arg" = "$fw_state" ]; then
    exit 1
  fi
done
exec "$REAL_MV" "\$@"
MV_SHIM_EOF
chmod +x "$box7/shim/mv"

if PATH="$box7/shim:$PATH" HOME="$box7/home" XDG_RUNTIME_DIR="$box7/xdg" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock >/dev/null 2>&1; then
  fail "dynamic clock must fail when state write fails"
fi
sleep 0.2
fw_cnt=$(count_live_daemons_for_state "$fw_state")
[ "$fw_cnt" = "0" ] || fail "failed state write must not leave detached worker alive (found $fw_cnt)"
[ "$(cat "$fw_branding")" = "KEEPME" ] || fail "failed state write must not overwrite branding file"

echo "[8/11] Regression: unrecorded detached worker exits cleanly without overwriting branding..."
box8=$(new_sandbox "orphan")
mkdir -p -m 0700 "$box8/xdg/omasaver" "$box8/home/.config/omarchy/branding"
orp_state="$box8/xdg/omasaver/dynamic.state"
orp_branding="$box8/home/.config/omarchy/branding/screensaver.txt"
printf 'PRESERVED\n' > "$orp_branding"

HOME="$box8/home" XDG_RUNTIME_DIR="$box8/xdg" XDG_STATE_HOME="" \
  bash "$OMASAVER_BIN" __daemon clock "unregisteredtoken12345" "$orp_state" </dev/null >/dev/null 2>&1 &
orp_pid=$!

waited=0
while (( waited < 45 )) && proc_is_live "$orp_pid"; do
  sleep 0.1
  waited=$(( waited + 1 ))
done
assert_dead "$orp_pid" "unrecorded detached worker must self-terminate without state record"
wait "$orp_pid" 2>/dev/null || true
[ "$(cat "$orp_branding")" = "PRESERVED" ] || fail "unrecorded detached worker must never modify branding file"

echo "[9/11] Regression: trailing-slash symlink bypass on runtime env dirs is rejected..."
box9=$(new_sandbox "trailing-symlink")
mkdir -p -m 0700 "$box9/real_target"
ln -s "$box9/real_target" "$box9/link_xdg"
HOME="$box9/home" XDG_RUNTIME_DIR="$box9/link_xdg/" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic clock >/dev/null
[ ! -e "$box9/real_target/omasaver" ] || fail "trailing-slash symlink XDG_RUNTIME_DIR must not be followed"
[ -f "$box9/home/.local/state/omasaver/dynamic.state" ] || fail "trailing-slash symlink XDG_RUNTIME_DIR must fall back safely"
HOME="$box9/home" XDG_RUNTIME_DIR="$box9/link_xdg/" XDG_STATE_HOME="" "$OMASAVER_BIN" dynamic stop >/dev/null

echo "[10/11] Regression: CLI input validation and atomic symlink-safe reset..."
box10=$(new_sandbox "cli-validation")
mkdir -p -m 0700 "$box10/home/.config/omarchy/branding"
if HOME="$box10/home" XDG_RUNTIME_DIR="$box10/xdg" "$OMASAVER_BIN" set --font >/dev/null 2>&1; then
  fail "missing --font option value must fail cleanly"
fi
if HOME="$box10/home" XDG_RUNTIME_DIR="$box10/xdg" "$OMASAVER_BIN" set --font invalid "ABC" >/dev/null 2>&1; then
  fail "invalid --font value must fail cleanly"
fi
if HOME="$box10/home" XDG_RUNTIME_DIR="$box10/xdg" "$OMASAVER_BIN" set --bogus "ABC" >/dev/null 2>&1; then
  fail "unknown flag in set must fail cleanly"
fi
if HOME="$box10/home" XDG_RUNTIME_DIR="$box10/xdg" "$OMASAVER_BIN" set "   " >/dev/null 2>&1; then
  fail "whitespace-only text in set must fail cleanly"
fi
HOME="$box10/home" XDG_RUNTIME_DIR="$box10/xdg" "$OMASAVER_BIN" set --font compact --subtitle "  ARCH   LINUX  " -- "-HI-" >/dev/null
[ -f "$box10/home/.config/omarchy/branding/screensaver.txt" ] || fail "set with '-- -HI-' should succeed"

printf 'CANARY_DO_NOT_OVERWRITE\n' > "$box10/secret_target"
ln -sf "$box10/secret_target" "$box10/home/.config/omarchy/branding/screensaver.txt"
HOME="$box10/home" XDG_RUNTIME_DIR="$box10/xdg" "$OMASAVER_BIN" reset >/dev/null
[ "$(cat "$box10/secret_target")" = "CANARY_DO_NOT_OVERWRITE" ] || fail "reset must not overwrite symlink target"

echo "[11/11] Regression: test/run effect validation and POSIX shell quoting..."
box11=$(new_sandbox "effect-validation")
for bad_eff in "--version" "-i" "--help" "not_an_effect" "matrix;id"; do
  if HOME="$box11/home" XDG_RUNTIME_DIR="$box11/xdg" "$OMASAVER_BIN" test "$bad_eff" >/dev/null 2>&1; then
    fail "test must reject invalid/flag effect '$bad_eff'"
  fi
  if HOME="$box11/home" XDG_RUNTIME_DIR="$box11/xdg" "$OMASAVER_BIN" run "$bad_eff" >/dev/null 2>&1; then
    fail "run must reject invalid/flag effect '$bad_eff'"
  fi
done

sed -n '/^_posix_quote_argv()/,/^}/p' "$OMASAVER_BIN" > "$box11/posix_quote.sh"
quoted_roundtrip=$(
  # shellcheck source=/dev/null
  . "$box11/posix_quote.sh"
  q=$(_posix_quote_argv "hello world" "it's" "a]]b" '$(id)')
  sh -c "printf '%s|%s|%s|%s\n' $q"
)
[ "$quoted_roundtrip" = "hello world|it's|a]]b|\$(id)" ] || fail "_posix_quote_argv round-trip failed: $quoted_roundtrip"

echo "ALL REGRESSION TESTS PASSED"
