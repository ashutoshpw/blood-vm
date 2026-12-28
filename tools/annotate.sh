#!/bin/sh
# On GitHub Actions, shows the end of FILE on the page of the run.
# Usage: tools/annotate.sh TITLE FILE
[ -n "${GITHUB_ACTIONS:-}" ] || exit 0
echo "::error title=$1::$({ grep -A 3 'not ok' "$2"; tail -n 12 "$2"; } | tail -c 3000 | sed 's/%/%25/g; s/$/%0A/' | tr -d '\r\n')"
