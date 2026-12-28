"""Prints a VM configuration for the integration tests and creates its files.

Usage: config.py DIR KERNEL INITRD CPUS [GUEST_DIR [MORE_BOOT_ARGS]]
"""
import json
import os
import sys

work, kernel, initrd, cpus = sys.argv[1:5]
seen_as = sys.argv[5] if len(sys.argv) > 5 else work
more = " " + sys.argv[6] if len(sys.argv) > 6 else ""
disk = bytearray(4 << 20)
disk[:16] = b"BLOODVM-DISK-OK\n"
with open(f"{work}/disk.img", "wb") as out:
    out.write(disk)
pmem = bytearray(3 << 20)
pmem[:16] = b"BLOODVM-PMEM-OK\n"
with open(f"{work}/pmem.img", "wb") as out:
    out.write(pmem)
# The serial number is what `stat` says about the image, wherever the monitor runs.
stat = os.stat(f"{work}/disk.img")
serial = f"{stat.st_dev}{stat.st_rdev}{stat.st_ino}"[:20] if seen_as == work else "SERIAL"
json.dump({
    "boot-source": {
        "kernel_image_path": kernel, "initrd_path": initrd,
        "boot_args": f"console=ttyS0 reboot=k panic=1 i8042.dumbkbd quiet t.cpus={cpus} t.disk={len(disk) // 512} t.serial={serial} t.memory=1{more}",
    },
    "drives": [{"drive_id": "data", "is_root_device": False, "is_read_only": False,
                "path_on_host": f"{seen_as}/disk.img"}],
    "machine-config": {"vcpu_count": int(cpus), "mem_size_mib": 256},
    "entropy": {},
    "vsock": {"guest_cid": 3, "uds_path": f"{seen_as}/v.sock"},
    "balloon": {"amount_mib": 32, "deflate_on_oom": False, "stats_polling_interval_s": 1,
                "free_page_hinting": True, "free_page_reporting": True},
    "pmem": [{"id": "pmem", "path_on_host": f"{seen_as}/pmem.img"}],
    "memory-hotplug": {"total_size_mib": 512},
}, sys.stdout)
