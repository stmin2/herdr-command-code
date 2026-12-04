#!/usr/bin/env bash
# End-to-end check for the Herdr + Command Code integration.
#
# Runs two checks:
#   1. The mod loads and reports the right sequence of states, using a fake
#      herdr binary so it never touches a live pane.
#   2. If run inside a Herdr pane (HERDR_ENV=1), it reports a real state and
#      prints how Herdr now sees this pane.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOD="$REPO_DIR/src/herdr-agent-state.ts"
LOG="$(mktemp)"
FAKE="$(mktemp)"
trap 'rm -f "$LOG" "$FAKE"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

command -v cmd >/dev/null 2>&1 || fail "cmd not found on PATH"
[ -f "$MOD" ] || fail "mod not found: $MOD"

# --- Check 1: load the mod headlessly against a fake herdr -----------------
cat >"$FAKE" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
exit 0
EOF
chmod +x "$FAKE"

printf '1/2 loading the mod headlessly (fake herdr)...\n'
: >"$LOG"
FAKE_LOG="$LOG" HERDR_ENV=1 HERDR_BIN_PATH="$FAKE" HERDR_PANE_ID=w9:p9 \
	timeout 180 cmd -p "Reply with the single word: ok" --mod "$MOD" >/dev/null 2>&1 \
	|| fail "headless cmd run failed"

grep -q 'report-agent w9:p9 --source commandcode --agent command-code --state working' "$LOG" \
	|| fail "no 'working' report was sent (is the mod loading?)"
grep -q 'report-agent w9:p9 --source commandcode --agent command-code --state idle' "$LOG" \
	|| fail "no 'idle' report was sent"
grep -q 'release-agent w9:p9 --source commandcode' "$LOG" \
	|| fail "no release report was sent on shutdown"

printf '  ok: reported working -> idle and released on exit\n'

# --- Check 2: real pane (only inside Herdr) --------------------------------
printf '2/2 checking a live Herdr pane...\n'
if [ "${HERDR_ENV:-}" != "1" ] || [ -z "${HERDR_BIN_PATH:-}" ] || [ -z "${HERDR_PANE_ID:-}" ]; then
	printf '  skipped: not running inside a Herdr pane\n'
	printf '\nAll runnable checks passed.\n'
	exit 0
fi

"$HERDR_BIN_PATH" pane report-agent "$HERDR_PANE_ID" \
	--source commandcode --agent command-code --state unknown \
	--seq "$(date +%s%N)" >/dev/null 2>&1 \
	|| printf '  (report-agent returned non-zero; state still shows if Herdr accepted it)\n'

"$HERDR_BIN_PATH" pane get "$HERDR_PANE_ID" 2>/dev/null | grep -q '"agent":"command-code"' \
	|| fail "Herdr does not show agent 'command-code' for $HERDR_PANE_ID"

printf '  ok: Herdr sees agent "command-code" in pane %s\n' "$HERDR_PANE_ID"
printf '\nAll checks passed.\n'
