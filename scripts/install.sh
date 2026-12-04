#!/usr/bin/env bash
# Install the Herdr integration mod for Command Code.
#
# Copies src/herdr-agent-state.ts into the user-scope mods directory so every
# Command Code session loads it, in every project. Idempotent: re-running
# overwrites the installed copy (safe after a `git pull`).
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOD_SRC="$REPO_DIR/src/herdr-agent-state.ts"
MOD_DIR="${COMMANDCODE_MODS_DIR:-$HOME/.commandcode/mods}"
MOD_DEST="$MOD_DIR/herdr-agent-state.ts"

fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

command -v cmd >/dev/null 2>&1 || fail "Command Code CLI 'cmd' not found on PATH"
command -v herdr >/dev/null 2>&1 || fail "Herdr CLI 'herdr' not found on PATH"
[ -f "$MOD_SRC" ] || fail "mod source not found: $MOD_SRC"

# Herdr must be new enough to accept resume commands (0.9.2+).
herdr_version="$(herdr --version 2>/dev/null | awk '{print $2}' | head -1)"
if [ -n "$herdr_version" ]; then
	# Portable major.minor comparison (BSD awk has no version sort helper).
	older="$(printf '%s\n' "$herdr_version" | awk -F. '
		{ if ($1+0 < 0 || ($1+0 == 0 && $2+0 < 9) || ($1+0 == 0 && $2+0 == 9 && $3+0 < 2)) print "yes" }
	')"
	if [ "$older" = "yes" ]; then
		printf 'warning: herdr %s is older than 0.9.2; state reports work but resume will be ignored\n' "$herdr_version" >&2
	fi
fi

mkdir -p "$MOD_DIR"
cp "$MOD_SRC" "$MOD_DEST"
printf 'installed %s\n' "$MOD_DEST"

printf '\nLoaded mods:\n'
cmd mods list

cat <<'EOF'

Next steps:
  1. Start herdr, then run `cmd` inside one of its panes.
  2. In another terminal, confirm Herdr sees the session:
       herdr agent list
     The Command Code pane should appear with agent "command-code".

Outside herdr (HERDR_ENV unset) the mod does nothing.
EOF
