# BloodVM

[![CI](https://github.com/ashutoshpw/blood-vm/actions/workflows/ci.yml/badge.svg)](https://github.com/ashutoshpw/blood-vm/actions/workflows/ci.yml)

**BloodVM is an independent alternative to [Firecracker](https://github.com/firecracker-microvm/firecracker), written in [Blood](https://blood-lang.org).** It runs Linux microVMs directly on Linux KVM or Apple’s Hypervisor.framework on Apple silicon Macs. You can build and run it without installing Firecracker.

BloodVM implements a subset of Firecracker 1.19’s API, command-line options and JSON configuration format. Existing clients can reuse supported requests. Check the [feature comparison and migration limits](docs/status.md#firecracker-and-bloodvm) before switching.

> **Experimental.** Run only trusted guests. BloodVM has not undergone a security audit.

[![An API client starts fresh Linux guests after BloodVM replaces Firecracker above the same KVM host](docs/media/bloodvm.webp)](docs/media/bloodvm.mp4)

[Watch the 35-second animation](docs/media/bloodvm.mp4) to see where BloodVM fits, how it manages a guest and how it prepares a snapshot.

## What does BloodVM replace?

On Linux, BloodVM takes Firecracker’s place as the user-space virtual machine monitor (VMM). KVM remains the host’s virtualization interface. For example, when a client sends `PUT /actions` with `{"action_type":"InstanceStart"}`, BloodVM parses the request and starts the configured guest itself.

| Design choice | BloodVM today | If BloodVM embedded Firecracker |
| --- | --- | --- |
| Implementation | Blood with a small C helper | A Blood front end plus Firecracker’s Rust implementation |
| VM execution | BloodVM calls the host hypervisor directly | Firecracker would run the guest on KVM |
| Runtime dependency | No Firecracker code or process required | The application would include or invoke Firecracker |
| Device models | BloodVM implements virtio, storage, networking and other devices | Firecracker would supply the device models |
| Performance and snapshots | BloodVM controls the I/O path, dirty tracking and snapshot format | Changes to those paths would require integrating with Firecracker internals |

The [architecture guide](docs/architecture.md#where-firecracker-fits) traces the implementation. The animation shows a change of monitor between boots. Start fresh guests when switching. BloodVM cannot resume a Firecracker snapshot.

## Quickstart

Boot Ubuntu 24.04 on an **x86-64 or arm64 Linux host**. You’ll need `curl`, `tar`, `sha256sum` and write access to `/dev/kvm`. If your system uses the `kvm` group, run `sudo usermod -aG kvm "$USER"` and log out and back in.

Choose a Linux build for your host. Both [stable releases](https://github.com/ashutoshpw/blood-vm/releases) and the [rolling nightly](https://github.com/ashutoshpw/blood-vm/releases/tag/nightly) include x86-64 and arm64 archives plus `SHA256SUMS`. Nightly builds follow successful pushes to `main` and may change between downloads. See the [release policy](docs/status.md#release-channels).

The commands below prefer a [local build](#build-from-source) in the repository root. Otherwise they download the nightly archive and verify its checksum. Use a fresh directory for each run.

The example downloads about 150 MB of public guest images from Firecracker’s test infrastructure. These are a Linux kernel and an Ubuntu root filesystem. BloodVM boots them with two vCPUs, 512 MiB of RAM and a read-only root disk.

```sh
mkdir bloodvm-quickstart && cd bloodvm-quickstart && (
set -e
arch=$(uname -m)
if [ -x "../.build/bloodvm-$arch" ]; then
  cp "../.build/bloodvm-$arch" ./bloodvm
else
  base=https://github.com/ashutoshpw/blood-vm/releases/download/nightly
  archive=bloodvm-nightly-$arch.tgz
  curl -fsSLO "$base/$archive"
  curl -fsSLO "$base/SHA256SUMS"
  sha256sum --check --ignore-missing SHA256SUMS
  tar xzf "$archive" --strip-components 1
fi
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
)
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
