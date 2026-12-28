#!/bin/sh
# Runs suites on this very Linux machine instead of a nested host: as root in a
# chroot, with KVM. Needs tools/setup.sh, tools/build-linux.sh and tools/fetch-x86.sh.
# Usage: tests/ci.sh SUITE...
cd "$(dirname -- "$0")/.."
export ARCH=x86_64 LINUX_HOST="sh -c" LC_ALL=C
failed=0
for suite; do
  case $suite in snapshot) set -- kvm;; *) set --;; esac
  "tests/$suite.sh" "$@" > ".build/$suite.out" 2>&1 < /dev/null
  verdict=$(tail -n 1 ".build/$suite.out"); echo "$suite: $verdict ($(grep -c '^ok\|\] ok ' ".build/$suite.out") checks)"
  [ "$verdict" = PASS ] && continue
  failed=1; grep -A 15 'not ok' ".build/$suite.out" | head -n 60; tail -n 20 ".build/$suite.out"
  tools/annotate.sh "$suite" ".build/$suite.out"
done
exit $failed
