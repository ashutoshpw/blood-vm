#!/bin/sh
# Builds .build/<program>-<arch> on macOS or Linux as static musl binaries.
# Usage: [PROGRAMS="bloodvm ..."] tools/build-linux.sh aarch64|x86_64 [blood build flags]
set -eu
cd "$(dirname -- "$0")/.."
arch=$1; shift
root=$PWD
mkdir -p .build
[ -f ".build/musl-$arch/usr/include/$arch-linux-musl/stdlib.h" ] || tools/cross/sysroot.sh "$arch"
for program in ${PROGRAMS:-bloodvm seccompiler jailer}; do
  rm -f ".build/$program-$arch"
  status=0
  BLOOD_MUSL_SYSROOT="$root/.build/musl-$arch" BLOOD_CC="$root/tools/cross/clang" \
    blood build "$program.main" --target "$arch-unknown-linux-musl" -o ".build/$program-$arch" "$@" > .build/build.log 2>&1 || status=$?
  grep -v 'unable to open library directory' .build/build.log || true
  [ $status = 0 ] || { tools/annotate.sh "$program-$arch" .build/build.log; exit $status; }
done
