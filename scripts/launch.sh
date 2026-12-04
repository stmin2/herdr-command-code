#!/bin/sh
# Launch Command Code (`cmd`) inside a Herdr plugin PANE (real PTY).
#
# Usage: launch.sh <task|resume-last|resume-named> [session-name]
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/common.sh
. "${SCRIPT_DIR}/common.sh"

mode="${1:-task}"
name="${2:-}"

ensure_cmd_path
ensure_agent_detection
install_mod

case "$mode" in
  task)
    exec cmd
    ;;
  resume-last)
    exec cmd -c
    ;;
  resume-named)
    if [ -z "$name" ] && [ -n "${HERDR_PLUGIN_CONTEXT_JSON:-}" ]; then
      name="$(printf '%s' "$HERDR_PLUGIN_CONTEXT_JSON" \
        | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{try{const j=JSON.parse(d);process.stdout.write(String(j.session_name||""))}catch{}})' 2>/dev/null || true)"
    fi
    if [ -z "$name" ]; then
      printf 'error: resume-named requires a session name (arg or HERDR_PLUGIN_CONTEXT_JSON.session_name)\n' >&2
      exit 1
    fi
    exec cmd --resume "$name"
    ;;
  *)
    printf 'error: unknown launch mode: %s\n' "$mode" >&2
    exit 1
    ;;
esac
