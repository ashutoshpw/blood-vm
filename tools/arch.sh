# Names the files the Linux tests need for ARCH (aarch64 unless set). Source it
# from the repository's root.
ARCH=${ARCH:-aarch64}
if [ "$ARCH" = aarch64 ]; then
  BUSYBOX=.assets/nested/bb/bin/busybox.static FIRECRACKER=.assets/firecracker
  KERNEL=.assets/guest/vmlinux-6.1.188 INITRD=.assets/guest/initramfs.cpio
else
  BUSYBOX=.assets/$ARCH/busybox FIRECRACKER=.assets/$ARCH/firecracker
  KERNEL=.assets/$ARCH/vmlinux INITRD=.assets/$ARCH/initramfs.cpio
fi

# module NAME FILE: a module for the nested host's kernel. A machine of its own
# has them, so FILE is empty then.
module() {
  if [ -n "${LINUX_HOST:-}" ]; then : > "$2"; else gunzip -c .assets/nested/linux/lib/modules/*/kernel/"$1".ko.gz > "$2"; fi
}
