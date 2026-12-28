# BloodVM

[![CI](https://github.com/ashutoshpw/bloodvm/actions/workflows/ci.yml/badge.svg)](https://github.com/ashutoshpw/bloodvm/actions/workflows/ci.yml)

BloodVM runs Linux microVMs on Linux with KVM and on Apple silicon Macs with Hypervisor.framework. It’s written in [Blood](https://blood-lang.org) and uses only the Blood standard library.

You can boot a guest from a JSON file or control it over a Unix socket. BloodVM implements a subset of Firecracker 1.19’s API, CLI and configuration format. Check [compatibility and known gaps](docs/status.md) before using existing tooling.

> **Experimental.** Run only trusted guests. BloodVM has not undergone a security audit.

[![BloodVM copies memory pages from a running Linux microVM into a snapshot](docs/media/bloodvm.webp)](docs/media/bloodvm.mp4)

[Watch the 23-second animation](docs/media/bloodvm.mp4) to follow a Firecracker API request through boot, live snapshot preparation and restore into a second microVM.

## Quickstart

Boot Ubuntu 24.04 on an **x86-64 or arm64 Linux host**. You’ll need `curl`, `tar` and write access to `/dev/kvm`. If your system uses the `kvm` group, run `sudo usermod -aG kvm "$USER"` and log out and back in.

The following commands download BloodVM v0.1.0 and about 150 MB of guest files from Firecracker’s public test images. The guest uses two vCPUs, 512 MiB of RAM and a read-only root disk.

```sh
mkdir bloodvm-quickstart && cd bloodvm-quickstart
arch=$(uname -m)
curl -fsSL https://github.com/ashutoshpw/bloodvm/releases/download/v0.1.0/bloodvm-v0.1.0-$arch.tgz | tar xz --strip-components 1
guest=https://s3.amazonaws.com/spec.ccfc.min/firecracker-ci/20261223-b7cee793f541-0/$arch
curl -fsSL -o kernel $guest/vmlinux-6.1.188
curl -fsSL -o ubuntu.squashfs $guest/ubuntu-24.04.squashfs
cat > vm.json <<'EOF'
{
  "boot-source": {"kernel_image_path": "kernel", "boot_args": "console=ttyS0 reboot=k panic=1"},
  "drives": [{"drive_id": "root", "path_on_host": "ubuntu.squashfs", "is_root_device": true, "is_read_only": true}],
  "machine-config": {"vcpu_count": 2, "mem_size_mib": 512}
}
EOF
./bloodvm --no-api --config-file vm.json
```

The guest opens a root shell on the serial console. Run `reboot` in the guest to exit.

## Choose a launch mode

From the quickstart directory, use the configuration file to start immediately.

```sh
./bloodvm --no-api --config-file vm.json
```

For API control, start the monitor in a separate session and configure the guest through the socket.

```sh
./bloodvm --api-sock /tmp/bloodvm.sock
```

Follow [Firecracker’s API walkthrough](https://github.com/firecracker-microvm/firecracker/blob/v1.19.0/docs/getting-started.md) with the socket path above. BloodVM also supports [preparing snapshots and recording working sets](docs/architecture.md#prepare-a-snapshot-while-the-guest-runs) on Linux.

## What’s included

- Virtio block, network, vsock, entropy, balloon, persistent memory and memory hotplug.
- Full and differential snapshots with file-backed restore or a user-space page fault handler.
- A metadata service, rate limiters, logs and metrics.
- Default seccomp filters on Linux and a separate jailer.

Platform support varies. PCI, CPU templates and asynchronous block I/O are among the [unsupported features](docs/status.md#unsupported-features).

## Build from source

From the repository root, install Blood and Zig into `.toolchain` and add Blood to your shell’s path.

```sh
tools/setup.sh
export PATH="$PWD/.toolchain/blood/bin:$PATH"
```

Choose the command for your target. For Linux builds, the cross-compiler scripts expect Clang 16 or newer at `/usr/bin/clang`. Check with `/usr/bin/clang --version`.

| Target | Command | Monitor |
| --- | --- | --- |
| Linux x86-64 | `tools/build-linux.sh x86_64` | `.build/bloodvm-x86_64` |
| Linux arm64 | `tools/build-linux.sh aarch64` | `.build/bloodvm-aarch64` |
| macOS on Apple silicon | `tools/build-mac.sh` on the Mac | `.build/bloodvm` |

See [how to run the tests](docs/status.md#checks) for unit tests and guest requirements.

## Performance

In the recorded nested KVM tests, BloodVM reduced snapshot pauses and disk usage. Starting from scratch took about as long as Firecracker, and BloodVM generally used more private monitor memory.

| Selected x86-64 measurements | BloodVM | Firecracker 1.19.0 |
| --- | --- | --- |
| Longest guest pause during the first snapshot, BloodVM using `/snapshot/prepare` | 24–27 ms | 299–323 ms |
| Full snapshot of a 512 MiB Linux guest, new file on `tmpfs` | 33–41 ms | 121–137 ms |
| Snapshot disk usage for that guest | 114 MiB | 512 MiB |
| Private memory per monitor | 323 kB | 261 kB |

Both monitors ran on the same virtualized AMD host. Results may differ on bare metal. See [benchmarks and methodology](docs/benchmarks.md) for arm64, service latency, I/O and raw data.

## Further reading

- [Architecture](docs/architecture.md) covers startup, device I/O and snapshot internals.
- [Status and tests](docs/status.md) lists verified configurations and open gaps.
- [Blood language notes](docs/blood-notes.md) collects compiler and runtime details for contributors.
- [Release notes for v0.1.0](docs/releases/v0.1.0.md) describe the Linux packages.

## License

[MIT](LICENSE)
