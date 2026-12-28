#!/bin/sh
# Packs .build/*-<arch> into .build/dist/bloodvm-v<version>-<arch>.tgz, with the
# licenses of everything linked in. Usage: tools/package.sh aarch64|x86_64
set -eu
cd "$(dirname -- "$0")/.."
arch=$1
version=$(sed -n 's/^const VERSION: str = "\(.*\)"$/\1/p' bloodvm/control.blood)
name=bloodvm-v$version-$arch
rm -rf ".build/dist/$name"; mkdir -p ".build/dist/$name/licenses"
for p in bloodvm jailer seccompiler; do install -m 755 ".build/$p-$arch" ".build/dist/$name/$p"; done
cp LICENSE ".build/dist/$name/"
blood=$(dirname "$(find .toolchain/blood/toolchains/v0.0.23/ -name THIRD-PARTY-NOTICES.md | head -n 1)")
for f in LICENSE THIRD-PARTY-NOTICES.md UNICODE-LICENSE.txt; do cp "$blood/$f" ".build/dist/$name/licenses/blood-$f"; done
cp .toolchain/zig/lib/libc/musl/COPYRIGHT ".build/dist/$name/licenses/musl-COPYRIGHT"
cp .toolchain/zig/LICENSE ".build/dist/$name/licenses/zig-LICENSE"
tar czf ".build/dist/$name.tgz" -C .build/dist "$name"
rm -rf ".build/dist/$name"
echo ".build/dist/$name.tgz"
