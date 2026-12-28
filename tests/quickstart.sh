#!/bin/sh
# Runs the commands of the README's quickstart on Linux with KVM and uses the guest
# they start. Usage: tests/quickstart.sh [PACKAGE.tgz], to try it before a release.
set -eu
readme=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)/README.md
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
awk '/^## Quickstart/ { on = 1 } on && /^```$/ { exit } code { print } on && /^```sh$/ { code = 1 }' "$readme" > "$work/commands"
if [ $# = 1 ]; then
  case $1 in /*) package=$1;; *) package=$PWD/$1;; esac
  mkdir "$work/.build"
  tar xzf "$package" -C "$work/.build" --strip-components 1
  mv "$work/.build/bloodvm" "$work/.build/bloodvm-$(uname -m)"
fi
cat "$work/commands"
cd "$work"
{ sleep "${BOOT:-20}"; echo 'echo "guest: $(. /etc/os-release; echo $PRETTY_NAME), $(id -un), $((6 * 7))"'; sleep 2; echo reboot; sleep 20; } |
  timeout 120 sh -eu "$work/commands" > "$work/log" 2>&1 || true
grep -aq 'guest: Ubuntu 24.04.* LTS, root, 42' "$work/log" && grep -aq 'exit_code=0' "$work/log" && echo PASS || { tail -n 40 "$work/log"; echo FAIL; exit 1; }
