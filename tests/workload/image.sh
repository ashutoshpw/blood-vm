#!/bin/sh
# Builds a disk image with Ubuntu 24.04, Python with NumPy, Node.js and two small
# web services. Runs as root on Linux and downloads some 150 MB.
# Usage: tests/workload/image.sh IMAGE
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
case $(uname -m) in x86_64) arch=amd64;; aarch64) arch=arm64;; esac
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
base=https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release
curl -fsSL -o "$work/SHA256SUMS" $base/SHA256SUMS
name=$(grep -o "ubuntu-base-[0-9.]*-base-$arch.tar.gz" "$work/SHA256SUMS" | sort -V | tail -n 1)
curl -fsSL -o "$work/$name" "$base/$name"
(cd "$work" && grep "$name\$" SHA256SUMS | sha256sum -c --quiet)
root=$work/root; mkdir "$root"; tar xzf "$work/$name" -C "$root"
cp /etc/resolv.conf "$root/etc/resolv.conf"
# The mount is private to this shell, so removing the files never reaches the host's /dev.
unshare -m sh -c 'mount --bind /dev "$1/dev" && chroot "$1" sh -c "$2"' sh "$root" 'export DEBIAN_FRONTEND=noninteractive
  apt-get -qq update && apt-get -qq install -y --no-install-recommends python3-numpy nodejs iproute2 && apt-get clean' > "$work/log" 2>&1 || { tail "$work/log"; exit 1; }
mkdir -p "$root/srv"; cp "$here/service.py" "$here/service.js" "$root/srv/"
install -m 755 "$here/init" "$root/sbin/workload"
rm -rf "$root/var/lib/apt/lists"/*
mke2fs -q -t ext4 -d "$root" "$1" 1200M
