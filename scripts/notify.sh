#!/bin/sh
# Send a Herdr toast notification from a workspace or pane.
# Usage: notify.sh [title] [body] [sound: request|done|none]
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/common.sh
. "${SCRIPT_DIR}/common.sh"

title="${1:-Command Code}"
body="${2:-}"
sound="${3:-request}"

if ! in_herdr; then
  printf 'error: notify.sh must run inside a Herdr environment (HERDR_ENV=1)\n' >&2
  exit 1
fi

if [ -n "$body" ]; then
  exec "$HERDR" notification show "$title" --body "$body" --sound "$sound"
else
  exec "$HERDR" notification show "$title" --sound "$sound"
fi
