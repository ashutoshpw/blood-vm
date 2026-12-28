#!/bin/sh
# Stamp a disposable Linux CI checkout before compiling either architecture.
set -eu
case "$GITHUB_REF" in
  refs/heads/main)
    base=$(sed -n 's/^const VERSION: str = "\(.*\)"$/\1/p' bloodvm/control.blood)
    version="$base-nightly.g$(git rev-parse HEAD | cut -c1-12)"
    ;;
  refs/tags/v*)
    version=${GITHUB_REF#refs/tags/v}
    if ! printf '%s\n' "$version" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'; then
      echo "Expected a stable vMAJOR.MINOR.PATCH tag, got $GITHUB_REF" >&2
      exit 1
    fi
    ;;
  *) echo "Unexpected release ref $GITHUB_REF" >&2; exit 1 ;;
esac
for file in bloodvm/control.blood jailer/main.blood; do
  sed -i "s/^const VERSION: str = .*/const VERSION: str = \"$version\"/" "$file"
  grep -Fx "const VERSION: str = \"$version\"" "$file"
done
