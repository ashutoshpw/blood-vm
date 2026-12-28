#!/bin/sh
# Checks on Linux with KVM who has the terminal, with ARCH's kernel from .assets.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init
cat > "$work/vm.json" <<J
{"boot-source": {"kernel_image_path": "$PWD/.assets/$ARCH/vmlinux", "initrd_path": "$work/initrd", "boot_args": "console=ttyS0 reboot=k panic=1"}, "drives": [], "machine-config": {"vcpu_count": 1, "mem_size_mib": 256}}
J
python3 -I tests/terminal.py ".build/bloodvm-$ARCH" --no-api --config-file "$work/vm.json" && echo PASS || { echo FAIL; exit 1; }
