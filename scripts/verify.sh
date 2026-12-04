#!/usr/bin/env bash
# End-to-end check for the Herdr + Command Code hybrid integration.
#
# Runs three checks:
#   1. Offline unit & plugin script tests (scripts/test.sh).
#   2. Loads the mod headlessly in real `cmd` against a fake `herdr` binary and
#      asserts it emits metadata, working -> idle, and release-agent on exit.
#   3. If run inside a live Herdr pane (HERDR_ENV=1), verifies Herdr lists
#      agent "command-code" on this pane.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOD="$REPO_DIR/src/herdr-agent-state.ts"
LOG="$(mktemp)"
FAKE="$(mktemp)"
trap 'rm -f "$LOG" "$FAKE"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

command -v cmd >/dev/null 2>&1 || fail "cmd not found on PATH"
[ -f "$MOD" ] || fail "mod not found: $MOD"

# --- Check 1: offline unit & plugin script tests ---------------------------
printf '1/3 running offline unit & plugin script tests...\n'
bash "$REPO_DIR/scripts/test.sh" || fail "offline tests failed"

# --- Check 2: load the mod headlessly against a fake herdr -----------------
cat >"$FAKE" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
exit 0
EOF
chmod +x "$FAKE"

printf '\n2/3 loading the mod headlessly (fake herdr)...\n'
: >"$LOG"
FAKE_LOG="$LOG" HERDR_ENV=1 HERDR_BIN_PATH="$FAKE" HERDR_SOCKET_PATH="" HERDR_PANE_ID=w9:p9 \
	timeout 180 cmd -p "Reply with the single word: ok" --mod "$MOD" >/dev/null 2>&1 \
	|| fail "headless cmd run failed"

grep -q 'report-metadata w9:p9 --source commandcode --agent command-code --display-agent command-code' "$LOG" \
	|| fail "no 'report-metadata' was sent"
grep -q 'report-agent w9:p9 --source commandcode --agent command-code --state working' "$LOG" \
	|| fail "no 'working' report was sent (is the mod loading?)"
grep -q 'report-agent w9:p9 --source commandcode --agent command-code --state idle' "$LOG" \
	|| fail "no 'idle' report was sent"
grep -q 'release-agent w9:p9 --source commandcode' "$LOG" \
	|| fail "no release report was sent on shutdown"

printf '  ok: reported metadata, working -> idle, and released on exit\n'

# --- Check 3: real pane (only inside Herdr) --------------------------------
printf '\n3/3 checking a live Herdr pane...\n'
if [ "${HERDR_ENV:-}" != "1" ] || [ -z "${HERDR_BIN_PATH:-}" ] || [ -z "${HERDR_PANE_ID:-}" ]; then
	printf '  skipped: not running inside a Herdr pane\n'
	printf '\nAll runnable checks passed.\n'
	exit 0
fi

current_pane_json="$("$HERDR_BIN_PATH" pane get "$HERDR_PANE_ID" 2>/dev/null || true)"
if printf '%s' "$current_pane_json" | grep -q '"agent":"' && ! printf '%s' "$current_pane_json" | grep -q '"agent":"command-code"'; then
	printf '  skipped: pane %s is currently owned by another active agent\n' "$HERDR_PANE_ID"
	printf '\nAll runnable checks passed.\n'
	exit 0
fi

"$HERDR_BIN_PATH" pane report-agent "$HERDR_PANE_ID" \
	--source commandcode --agent command-code --state unknown \
	--seq "$(date +%s)000" >/dev/null 2>&1 \
	|| printf '  (report-agent returned non-zero; state still shows if Herdr accepted it)\n'

"$HERDR_BIN_PATH" pane get "$HERDR_PANE_ID" 2>/dev/null | grep -q '"agent":"command-code"' \
	|| fail "Herdr does not show agent 'command-code' for $HERDR_PANE_ID"

printf '  ok: Herdr sees agent "command-code" in pane %s\n' "$HERDR_PANE_ID"
printf '\nAll checks passed.\n'
