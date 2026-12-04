#!/usr/bin/env bash
# Uninstall the Herdr integration mod for Command Code.
set -euo pipefail

MOD_DIR="${COMMANDCODE_MODS_DIR:-$HOME/.commandcode/mods}"
MOD_DEST="$MOD_DIR/herdr-agent-state.ts"

if [ -f "$MOD_DEST" ]; then
	rm -f "$MOD_DEST"
	printf 'removed %s\n' "$MOD_DEST"
else
	printf 'nothing to remove at %s\n' "$MOD_DEST"
fi

# Releasing on exit needs Herdr running; ignore failures when it is not.
if [ "${HERDR_ENV:-}" = "1" ] && [ -n "${HERDR_BIN_PATH:-}" ] && [ -n "${HERDR_PANE_ID:-}" ]; then
	"$HERDR_BIN_PATH" pane release-agent "$HERDR_PANE_ID" \
		--source commandcode --agent command-code --seq "$(date +%s%N)" >/dev/null 2>&1 || true
fi

printf '\nRestart Command Code for the change to take effect.\n'
