#!/bin/sh
# Shared helpers for the Command Code Herdr hybrid plugin + Mod.
# POSIX sh for Linux, macOS, and Windows (Git Bash). Safe outside Herdr.

: "${HERDR_BIN_PATH:=herdr}"
HERDR="$HERDR_BIN_PATH"
PANE_ID="${HERDR_PANE_ID:-}"

# Plugin root: Herdr sets HERDR_PLUGIN_ROOT for plugin actions/panes; fall back
# to this script's parent directory when invoked directly.
if [ -z "${HERDR_PLUGIN_ROOT:-}" ]; then
  HERDR_PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fi

MOD_SRC="${HERDR_PLUGIN_ROOT}/src/herdr-agent-state.ts"
MOD_DIR="${COMMANDCODE_MODS_DIR:-$HOME/.commandcode/mods}"
MOD_DEST="${MOD_DIR}/herdr-agent-state.ts"

in_herdr() {
  [ "${HERDR_ENV:-}" = "1" ]
}

# Non-interactive Herdr plugin shells often lack PATH entries added by
# interactive shell rc files (fnm, nvm, volta, mise, homebrew, npm-global).
ensure_cmd_path() {
  if command -v cmd >/dev/null 2>&1; then
    return 0
  fi
  for candidate in \
    "$HOME/.local/share/fnm/aliases/default/bin" \
    "$HOME/.fnm/aliases/default/bin" \
    "$HOME/.volta/bin" \
    "$HOME/.local/share/mise/shims" \
    "$HOME/.asdf/shims" \
    "$HOME/.npm-global/bin" \
    "$HOME/.local/bin" \
    "/opt/homebrew/bin" \
    "/usr/local/bin"; do
    if [ -x "${candidate}/cmd" ]; then
      PATH="${candidate}:${PATH}"
      export PATH
      return 0
    fi
  done
  # Fallback: scan fnm / nvm installed node versions
  for candidate in \
    "$HOME"/.local/share/fnm/node-versions/*/installation/bin \
    "$HOME"/.nvm/versions/node/*/bin; do
    if [ -x "${candidate}/cmd" ]; then
      PATH="${candidate}:${PATH}"
      export PATH
      return 0
    fi
  done
}

# Copy the TypeScript Mod into Command Code's user-scope mods dir if missing
# or outdated. Copying (instead of symlinking) stays safe on Windows and when
# the plugin directory is moved or uninstalled.
install_mod() {
  [ -f "$MOD_SRC" ] || {
    printf 'error: mod source not found: %s\n' "$MOD_SRC" >&2
    return 1
  }
  mkdir -p "$MOD_DIR"
  if [ ! -f "$MOD_DEST" ] || ! cmp -s "$MOD_SRC" "$MOD_DEST"; then
    cp "$MOD_SRC" "$MOD_DEST"
  fi
}

# Seed the fallback agent-detection rules into Herdr's plugin config dir.
ensure_agent_detection() {
  src="${HERDR_PLUGIN_ROOT}/config/agent-detection/cmd.toml"
  [ -f "$src" ] || return 0
  if [ -n "${HERDR_PLUGIN_CONFIG_DIR:-}" ]; then
    dest_dir="${HERDR_PLUGIN_CONFIG_DIR}/agent-detection"
    mkdir -p "$dest_dir"
    dest="${dest_dir}/cmd.toml"
    if [ ! -f "$dest" ] || ! cmp -s "$src" "$dest"; then
      cp "$src" "$dest"
    fi
  fi
}
