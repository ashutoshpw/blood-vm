#!/bin/sh
# Lay out the musl sysroot Blood expects (.build/musl-<arch>) from the musl
# that Zig bundles. Usage: tools/cross/sysroot.sh aarch64|x86_64
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
arch=$1
zig="$root/.toolchain/zig/zig"
dest="$root/.build/musl-$arch/usr/lib/$arch-linux-musl"
headers="$root/.build/musl-$arch/usr/include/$arch-linux-musl"
export ZIG_GLOBAL_CACHE_DIR="$root/.toolchain/cache/zig"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$dest"
echo 'int main(void){return 0;}' > "$work/t.c"
: > "$work/empty.c"
(cd "$work" && "$zig" cc "--target=$arch-linux-musl" -static t.c -o t -v 2> log)
# On Linux it first links a few times to try things out.
link=$(grep '^ld.lld' "$work/log" | tail -n 1 | tr ' ' '\n')
cp "$(printf '%s\n' "$link" | grep '/crt1\.o$')" "$dest/crt1.o"
# Zig splits musl over three archives; Blood names only libc.a, so join them.
{
  echo "CREATE $dest/libc.a"
  printf '%s\n' "$link" | grep -E '/(libc|libzigc|libcompiler_rt)\.a$' | sed 's/^/ADDLIB /'
  printf 'SAVE\nEND\n'
} | "$zig" ar -M
# musl has no code in crti/crtn on these targets, and libm is part of libc.
for o in crti crtn; do /usr/bin/clang "--target=$arch-unknown-linux-musl" -c "$work/empty.c" -o "$dest/$o.o"; done
rm -f "$dest/libm.a"; "$zig" ar rcs "$dest/libm.a"
mkdir -p "$headers"
for from in generic-musl "$arch-linux-musl"; do cp -R "$root/.toolchain/zig/lib/libc/include/$from/." "$headers"; done
