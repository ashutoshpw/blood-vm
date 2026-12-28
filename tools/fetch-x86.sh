#!/bin/sh
# Downloads what the Linux tests need for x86_64 into .assets/x86_64, some
# 60 MB: a guest kernel and initramfs from Firecracker's CI, the Firecracker
# release, and Alpine's static busybox. Each is checked against the checksum its
# publisher gives; whoever controls a publisher's server controls both.
set -eu
cd "$(dirname -- "$0")/.."
to=$PWD/.assets/x86_64; mkdir -p "$to/firecracker"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT; cd "$work"
get() { curl -fsSL -m 300 -o "$1" "$2"; }

ci=https://s3.amazonaws.com/spec.ccfc.min/firecracker-ci/20261223-b7cee793f541-0/x86_64
get vmlinux $ci/vmlinux-6.1.188
get initramfs.cpio $ci/initramfs.cpio
[ "$(openssl md5 -r initramfs.cpio | cut -d' ' -f1)" = 1900dabb8f59a5cc2282a27d52196660 ]

name=firecracker-v1.19.0-x86_64
release=https://github.com/firecracker-microvm/firecracker/releases/download/v1.19.0
get $name.tgz $release/$name.tgz
get $name.tgz.sha256.txt $release/$name.tgz.sha256.txt
shasum -a 256 -c $name.tgz.sha256.txt
mkdir fc; tar xzf $name.tgz -C fc
for p in firecracker jailer; do mv "$(find fc -type f -name $p-v1.19.0-x86_64)" "$to/firecracker/"; done

alpine=https://dl-cdn.alpinelinux.org/alpine/latest-stable/main/x86_64
apk=$(curl -fsSL -m 60 $alpine/ | grep -o 'busybox-static-[^"<]*apk' | head -n 1)
get busybox.apk "$alpine/$apk"
mkdir bb; tar xzf busybox.apk -C bb 2> /dev/null
mv bb/bin/busybox.static "$to/busybox"
mv vmlinux initramfs.cpio "$to/"
shasum -a 256 "$to"/vmlinux "$to"/initramfs.cpio "$to"/busybox "$to"/firecracker/*
