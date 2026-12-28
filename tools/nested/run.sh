#!/bin/sh
# Boots a Linux/KVM host inside BloodVM on this Mac and runs SCRIPT in it.
# Usage: tools/nested/run.sh SCRIPT [SECONDS] [DEST=SRC ...]; prints what the script printed.
#
# With LINUX_HOST="ssh you@machine" the script runs on that machine instead, as
# root in a chroot of the same files, with its own mounts, processes and network.
# L1_DISK names a disk image for the nested host.
# ARCH=x86_64 takes the programs and guests for such a machine.
set -eu
cd "$(dirname -- "$0")/../.."
script=$1; limit=${2:-20}; shift; [ $# -eq 0 ] || shift
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
N=.assets/nested; . tools/arch.sh
set -- bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir guest=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tools/nested/init run.sh="$script" \
  bin/bloodvm=.build/bloodvm-$ARCH bin/firecracker="$FIRECRACKER/firecracker-v1.19.0-$ARCH" \
  guest/Image="$KERNEL" guest/initrd="$INITRD" "$@"
if [ -n "${LINUX_HOST:-}" ]; then python3 -I tools/nested/remote.py "$LINUX_HOST" "$limit" "$@"; exit; fi
python3 -I tools/nested/mkcpio.py "$work/l1.cpio" "$@"
disk=; [ -z "${L1_DISK:-}" ] || disk='{"drive_id": "disk", "path_on_host": "'$L1_DISK'", "is_root_device": false}'
cat > "$work/l1.json" <<J
{"boot-source": {"kernel_image_path": "$PWD/$N/Image", "initrd_path": "$work/l1.cpio", "boot_args": "console=ttyS0 reboot=k panic=1 loglevel=4 ${L1_ARGS:-}"},
 "drives": [$disk], "machine-config": {"vcpu_count": ${L1_CPUS:-4}, "mem_size_mib": ${L1_MIB:-1536}}, "entropy": {}}
J
.build/bloodvm --no-api --config-file "$work/l1.json" --nested < /dev/null > "$work/log" 2>&1 & vm=$!
( sleep "$limit"; kill $vm ) > /dev/null 2>&1 & timer=$!
wait $vm || true
kill $timer 2>/dev/null || true; wait $timer 2>/dev/null || true
tr -d '\r' < "$work/log"
