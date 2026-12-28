#!/bin/sh
# Installs the pinned compilers into .toolchain, on a Mac with Apple silicon or on
# Linux: Blood 0.0.23, and Zig 0.17.1, which links the static Linux programs.
# Building for Linux also needs Clang at /usr/bin/clang.
set -eu
cd "$(dirname -- "$0")/.."
mkdir -p .toolchain
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
sum() { if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
if [ ! -x .toolchain/blood/bin/blood ]; then
  # The installer checks what it downloads.
  curl -fsSL -o "$work/install.sh" https://raw.githubusercontent.com/anomalyco/blood/v0.0.23/tools/install/install.sh
  sh "$work/install.sh" --version 0.0.23 --root "$PWD/.toolchain/blood"
fi
if [ ! -x .toolchain/zig/zig ]; then
  case $(uname -sm) in
    "Darwin arm64") name=zig-aarch64-macos want=75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d;;
    "Linux x86_64") name=zig-x86_64-linux want=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a;;
    "Linux aarch64") name=zig-aarch64-linux want=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795;;
    *) echo "no compilers for $(uname -sm)" >&2; exit 1;;
  esac
  curl -fsSL -o "$work/zig.tar.xz" "https://ziglang.org/download/0.17.1/$name-0.17.1.tar.xz"
  [ "$(sum "$work/zig.tar.xz")" = $want ] || { echo "Zig's checksum is wrong" >&2; exit 1; }
  mkdir -p .toolchain/zig; tar xJf "$work/zig.tar.xz" -C .toolchain/zig --strip-components 1
fi
echo "ready: export PATH=\"$PWD/.toolchain/blood/bin:\$PATH\""
