#!/usr/bin/env bash
#
# test-checkin.sh — covers the non-GUI logic (arm/disarm/log/status/summary
# and the armed-gate). The zenity popup itself isn't exercised here; the
# `poll` path is reduced to its testable core via `log`.
#
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
checkin="$here/../bin/checkin"

# Isolate all state and output under a throwaway dir.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export XDG_STATE_HOME="$tmp/state"
export NOTES_DIR="$tmp/notes"
export DAILY_SUBDIR="10-Daily"
export CHECKIN_CONFIG="/nonexistent-on-purpose"

today="$(date +%F)"
logf="$NOTES_DIR/10-Daily/$today/habit-log.md"

pass=0 fail=0
check() { # description  expected  actual
    if [ "$2" = "$3" ]; then pass=$((pass+1)); printf '  ok   %s\n' "$1"
    else fail=$((fail+1)); printf '  FAIL %s\n       expected: %s\n       actual:   %s\n' "$1" "$2" "$3"; fi
}
contains() { # description  needle  file
    if grep -qF "$2" "$3" 2>/dev/null; then pass=$((pass+1)); printf '  ok   %s\n' "$1"
    else fail=$((fail+1)); printf '  FAIL %s (missing: %s)\n' "$1" "$2"; fi
}

echo "checkin tests"

# Fresh state: not armed.
check "status before arm" "not armed" "$(bash "$checkin" status)"

# Disarmed poll is a silent no-op and writes nothing.
bash "$checkin" poll
check "poll while disarmed writes no log" "absent" "$([ -f "$logf" ] && echo present || echo absent)"

# Arm: seeds the log and reports armed.
bash "$checkin" arm >/dev/null
check "armed after arm" "armed for $today — 0 entries logged" "$(bash "$checkin" status)"
contains "log seeded with header" "| Time | Past hour |" "$logf"
contains "log frontmatter has date" "date: $today" "$logf"

# Log a normal entry.
bash "$checkin" log "wrote code, drank water" >/dev/null
contains "normal entry appended" "wrote code, drank water" "$logf"
check "entry count = 1" "armed for $today — 1 entries logged" "$(bash "$checkin" status)"

# Pipe characters must be sanitised so the table can't break.
bash "$checkin" log "a | b | c" >/dev/null
contains "pipes sanitised to slashes" "a / b / c" "$logf"

# Empty entry becomes the no-response marker.
bash "$checkin" log "" >/dev/null
contains "empty entry -> (no response)" "(no response)" "$logf"

# Summary prints the table.
contains "summary shows header" "Habit log — $today" <(bash "$checkin" summary)

# Disarm: stops the day, poll goes quiet again.
bash "$checkin" disarm >/dev/null
check "status after disarm" "not armed" "$(bash "$checkin" status)"

# --- hourly nudges -----------------------------------------------------

nudge_cfg="$tmp/nudges.env"
cat > "$nudge_cfg" <<'EOF'
CHECKIN_NUDGES="
# comment line
09:Morning stretch
10:Trash run — 2 bags out
10:Second ten-o-clock item
19:Evening trash run
"
EOF

p9="$(CHECKIN_CONFIG="$nudge_cfg" bash "$checkin" prompt 9)"
contains "leading-zero hour 09 matches 9" "→ Morning stretch" <(printf '%s\n' "$p9")

p10="$(CHECKIN_CONFIG="$nudge_cfg" bash "$checkin" prompt 10)"
contains "hour 10 includes first nudge" "→ Trash run — 2 bags out" <(printf '%s\n' "$p10")
contains "hour 10 includes second nudge" "→ Second ten-o-clock item" <(printf '%s\n' "$p10")

p12="$(CHECKIN_CONFIG="$nudge_cfg" bash "$checkin" prompt 12)"
if grep -qF "→" <<< "$p12"; then
    fail=$((fail+1)); printf '  FAIL unmatched hour 12 should have no nudges\n'
else
    pass=$((pass+1)); printf '  ok   unmatched hour 12 has no nudges\n'
fi

# --- poll lockdir & stale-lock recovery --------------------------------

stubdir="$tmp/bin"
mkdir -p "$stubdir"
cat > "$stubdir/zenity" <<'EOF'
#!/usr/bin/env bash
printf 'stubbed poll answer\n'
EOF
cat > "$stubdir/osascript" <<'EOF'
#!/usr/bin/env bash
printf 'stubbed poll answer\n'
EOF
chmod +x "$stubdir/zenity" "$stubdir/osascript"

bash "$checkin" arm >/dev/null
lockdir="$XDG_STATE_HOME/checkin/poll.lock.d"

# 1. Normal poll logs and releases lockdir.
PATH="$stubdir:$PATH" bash "$checkin" poll
check "normal poll logs entry" "armed for $today — 4 entries logged" "$(bash "$checkin" status)"
check "lockdir removed after normal poll" "absent" "$([ -d "$lockdir" ] && echo present || echo absent)"

# 2. Live lockdir (running PID) prevents overlapping poll.
sleep 30 &
live_pid=$!
mkdir -p "$lockdir"
printf '%s\n' "$live_pid" > "$lockdir/pid"
PATH="$stubdir:$PATH" bash "$checkin" poll
check "live lock blocks overlapping poll" "armed for $today — 4 entries logged" "$(bash "$checkin" status)"
check "live lockdir preserved" "present" "$([ -d "$lockdir" ] && echo present || echo absent)"
kill "$live_pid" 2>/dev/null || true
wait "$live_pid" 2>/dev/null || true

# 3. Stale lockdir (dead PID) is reclaimed automatically.
PATH="$stubdir:$PATH" bash "$checkin" poll
check "stale dead-PID lock reclaimed" "armed for $today — 5 entries logged" "$(bash "$checkin" status)"
check "lockdir cleaned after dead-PID reclaim" "absent" "$([ -d "$lockdir" ] && echo present || echo absent)"

# 4. Legacy PID-less stale lockdir (older than 1 minute) is reclaimed.
mkdir -p "$lockdir"
touch -t 202001010000 "$lockdir"
PATH="$stubdir:$PATH" bash "$checkin" poll
check "legacy stale lockdir reclaimed" "armed for $today — 6 entries logged" "$(bash "$checkin" status)"
check "lockdir cleaned after legacy reclaim" "absent" "$([ -d "$lockdir" ] && echo present || echo absent)"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
