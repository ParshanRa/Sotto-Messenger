#!/usr/bin/env sh
set -eu
SELF="$0"
if command -v readlink >/dev/null 2>&1; then
    RESOLVED="$(readlink -f -- "$SELF" 2>/dev/null || true)"
    [ -n "$RESOLVED" ] && SELF="$RESOLVED"
fi
DIR="$(CDPATH= cd -- "$(dirname -- "$SELF")" && pwd)"
exec node "$DIR/sotto-linux.mjs" "$@"
