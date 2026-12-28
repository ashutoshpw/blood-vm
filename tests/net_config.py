"""Prints a VM configuration with one tap interface: net_config.py free|limited [BULK_MIB]

The limited one also rate-limits a root disk and the entropy device.
"""
import json
import sys

limited = sys.argv[1] == "limited"
bulk = f" t.bulk={sys.argv[2]}" if len(sys.argv) > 2 else ""
mac, mtu = "06:00:ac:10:00:02", 1400 if limited else 1500
drives, entropy = [], {}
nic = {"iface_id": "eth0", "host_dev_name": "tap0", "guest_mac": mac}
if limited:
    # 1 MiB/s, so the 2 MB transfers must take a while.
    limit = {"bandwidth": {"size": 262144, "refill_time": 250}, "ops": {"size": 2000, "refill_time": 1000}}
    nic |= {"mtu": mtu, "rx_rate_limiter": limit, "tx_rate_limiter": limit}
    entropy = {"rate_limiter": {"bandwidth": {"size": 8192, "refill_time": 100}}}
    # The root disk is named second but must come up as /dev/vda.
    drives = [{"drive_id": "other", "is_root_device": False, "path_on_host": "/guest/tun.ko"},
              {"drive_id": "root", "is_root_device": True, "is_read_only": True, "partuuid": "b100d001-01",
               "path_on_host": "/guest/root.img", "rate_limiter": limit}]
json.dump({
    "boot-source": {
        "kernel_image_path": "/guest/Image", "initrd_path": "/guest/test-initrd",
        "boot_args": f"console=ttyS0 reboot=k panic=1 quiet t.cpus=2 t.ip=172.16.0.2 t.peer=172.16.0.1 t.mac={mac} t.mtu={mtu}{bulk}{' t.limited=1 -- for-init' if limited else ''}",
    },
    "machine-config": {"vcpu_count": 2, "mem_size_mib": 256},
    "drives": drives, "entropy": entropy, "network-interfaces": [nic],
}, sys.stdout)
