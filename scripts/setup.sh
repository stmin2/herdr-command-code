#!/bin/sh
# Herdr plugin setup action: installs the Command Code Mod and seeds fallback
# agent-detection rules. Idempotent and safe to re-run after plugin updates.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/common.sh
. "${SCRIPT_DIR}/common.sh"

command -v cmd >/dev/null 2>&1 || {
  printf 'error: Command Code CLI "cmd" not found on PATH\n' >&2
  exit 1
}

install_mod
ensure_agent_detection

printf 'Command Code <-> Herdr integration ready.\n'
printf '  mod: %s\n' "$MOD_DEST"
if [ -n "${HERDR_PLUGIN_CONFIG_DIR:-}" ]; then
  printf '  agent-detection: %s/agent-detection/cmd.toml\n' "$HERDR_PLUGIN_CONFIG_DIR"
fi
