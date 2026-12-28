#!/bin/sh
# Compares BloodVM's snapshots with Firecracker's on nested Linux/KVM: how long
# saving one takes and how large it is, how soon a restored guest answers, how
# fast it then works (tests/guest/restored.c has the letters), and what idle
# clones cost. The files are in memory (tmpfs), then on ext4, there also with a
# cold page cache. Usage: tests/bench-restore.sh [RUNS]
# MONITORS names other ones to compare; `NAME+list` restores with a working set.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tests/tiny_kernel.py "$work/loop" $ARCH forever
tools/cross/clang --target=$ARCH-linux-musl -static -O2 -s tests/restore.c -o "$work/restore"
tools/cross/clang --target=$ARCH-linux-musl -static -O2 -s tests/guest/restored.c -o "$work/restored"
python3 -I tools/nested/mkcpio.py "$work/letters" dev=@dir dev/console=@node:5:1 dev/ttyS0=@node:4:64 init="$work/restored"
cat > "$work/init" <<'S'
#!/bin/busybox sh
while :; do printf '\001'; done
S
python3 -I tools/nested/mkcpio.py "$work/shell" bin=@dir dev=@dir dev/console=@node:5:1 bin/busybox="$BUSYBOX" init="$work/init"
set -- "${1:-15}"
runs=$1; shift
modules="virtio_mmio crc16 mbcache jbd2 ext4 virtio_blk"
for m in drivers/virtio/virtio_mmio lib/crc/crc16 fs/mbcache fs/jbd2/jbd2 fs/ext4/ext4 drivers/block/virtio_blk; do
  module $m "$work/${m##*/}.ko"
  set -- "$@" guest/${m##*/}.ko="$work/${m##*/}.ko"
done
python3 -I tools/nested/mkext.py "$work/disk" 6144
cat > "$work/script" <<S
runs=$runs monitors="${MONITORS:-bloodvm bloodvm+list firecracker}" modules="$modules"
S
cat >> "$work/script" <<'S'
# Another machine has its own disk, and no use for these modules.
if [ -s /guest/ext4.ko ]; then
  for m in $modules; do insmod /guest/$m.ko; done
  mkdir /disk; mount -t ext4 /dev/vda /disk
else
  mkdir -p /guest/disk; ln -s /guest/disk /disk
fi
console='"boot_args":"console=ttyS0 quiet reboot=k panic=1"'
letters='{"kernel_image_path":"/guest/Image","initrd_path":"/guest/letters",'"$console"'}'
compare() { restore $runs "$@" $monitors; rm -f $DIR/*.memory; }
for DIR in /tmp /disk; do
  export DIR
  echo "a bare loop, files in $DIR"
  compare 128 '{"kernel_image_path":"/guest/loop","boot_args":"console=ttyS0"}' ''
  echo "Linux with a shell, files in $DIR"
  compare 128 '{"kernel_image_path":"/guest/Image","initrd_path":"/guest/shell",'"$console"'}' ''
  echo "Linux with a program, files in $DIR"
  LIST=pswf CLONES=8 compare 512 "$letters" pswf
  echo "Linux with a program, resumed 100 ms after the load, files in $DIR"
  LIST=psw PAUSED=100 compare 512 "$letters" psw
  echo "Linux with a program that uses other pages than the list's, files in $DIR"
  LIST=ps compare 512 "$letters" pt
done
echo "Linux with a program, cold page cache, files in $DIR"
LIST=psw COLD=1 compare 512 "$letters" psw
S
L1_DISK=$work/disk L1_MIB=3072 tools/nested/run.sh "$work/script" 580 bin/restore="$work/restore" guest/loop="$work/loop" guest/shell="$work/shell" guest/letters="$work/letters" "$@" ${EXTRA:-} 2>&1 | grep -aE '^(restore|snapshot|clones|a bare|Linux with)|rror|not found|panic|Killed|stopped'
