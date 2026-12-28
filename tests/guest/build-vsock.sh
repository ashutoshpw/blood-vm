#!/bin/sh
# Builds the vsock test program for the guest and for this Mac.
set -eu
cd "$(dirname -- "$0")/../.."
. tools/arch.sh
mkdir -p .build
tools/cross/clang --target=$ARCH-linux-musl -static -O2 -s tests/guest/vsock.c -o .build/vsock-guest
cc -O2 tests/guest/vsock.c -o .build/vsock-host
