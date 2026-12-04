#!/bin/sh
# Uninstall the Herdr integration mod for Command Code (and seeded detection rules).
set -eu

MOD_DIR="${COMMANDCODE_MODS_DIR:-$HOME/.commandcode/mods}"
MOD_DEST="${MOD_DIR}/herdr-agent-state.ts"

if [ -f "$MOD_DEST" ]; then
  rm -f "$MOD_DEST"
  printf 'removed %s\n' "$MOD_DEST"
else
  printf 'nothing to remove at %s\n' "$MOD_DEST"
fi

if [ -n "${HERDR_PLUGIN_CONFIG_DIR:-}" ]; then
  DETECTION_DEST="${HERDR_PLUGIN_CONFIG_DIR}/agent-detection/cmd.toml"
  if [ -f "$DETECTION_DEST" ]; then
    rm -f "$DETECTION_DEST"
    printf 'removed %s\n' "$DETECTION_DEST"
  fi
fi

# Releasing on exit needs Herdr running; ignore failures when it is not.
if [ "${HERDR_ENV:-}" = "1" ] && [ -n "${HERDR_BIN_PATH:-}" ] && [ -n "${HERDR_PANE_ID:-}" ]; then
  "$HERDR_BIN_PATH" pane release-agent "$HERDR_PANE_ID" \
    --source commandcode --agent command-code --seq "$(date +%s)000" >/dev/null 2>&1 || true
fi

printf '\nRestart Command Code for the change to take effect.\n'
