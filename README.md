# BloodVM

[![CI](https://github.com/ashutoshpw/bloodvm/actions/workflows/ci.yml/badge.svg)](https://github.com/ashutoshpw/bloodvm/actions/workflows/ci.yml)

BloodVM is a virtual machine monitor for microVMs, written from scratch in [Blood](https://blood-lang.org). It speaks [Firecracker](https://github.com/firecracker-microvm/firecracker)'s API and takes its command line and configuration files, so existing tools can drive it. It has no dependencies besides Blood's standard library.

> **Experimental.** BloodVM has not had a security audit. Don't run untrusted guests on it yet.

[![Animated preview of BloodVM booting a Linux microVM from a configuration file](docs/media/bloodvm.webp)](docs/media/bloodvm.mp4)

[Watch the 24-second launch video](docs/media/bloodvm.mp4) for an illustrated walkthrough of booting a microVM, using the Firecracker API, and preparing a snapshot while Linux runs.

## Features

- Linux guests on KVM (x86-64 and arm64) and on macOS with Apple silicon
- Virtio block, network, vsock, entropy, balloon, persistent memory and memory hotplug
- Full and differential snapshots, restored from a file or by a page fault handler
- Metadata service, rate limiters, logs and metrics
- Seccomp filters on by default, and a jailer

[docs/status.md](docs/status.md) lists what is tested and what is missing. The largest gaps are CPU templates, PCI and asynchronous block I/O.

## Quickstart

On Linux with KVM, x86-64 or arm64. This downloads BloodVM and some 150 MB of guest, Ubuntu 24.04 from Firecracker's public test images, and boots it. You need write access to `/dev/kvm`: `sudo usermod -aG kvm $USER`, then log in again.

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

You are logged in as root on the guest's console. `reboot` ends the VM.

## Performance

Compared with Firecracker 1.19.0 on the same machine, taking turns, medians:

| | x86-64 (AMD EPYC 9355P) | arm64 (Apple M5) |
| --- | --- | --- |
| First use of free memory after a restore | 6-7x faster | 8.8x faster |
| Longest standstill of a busy VM for its first snapshot, copied ahead | 12x shorter (24-27 ms against 299-323 ms) | 16x shorter or more |
| Full snapshot | 3-4x faster | 3x faster |
| Longest wait of a web client during a snapshot, Python on Ubuntu | 1.8-2x shorter, 4x copied ahead | not measured |
| Size of a full snapshot, 512 MiB guest | 4.5x smaller | 4.6x smaller |
| Read 1 MiB from disk into scattered pages | 3.4x faster | 5.7x faster |
| Read 4 KiB from disk | 1.7x faster | 1.6x faster |
| Ping | 1.7x faster | 1.6x faster |
| `InstanceStart`, configured 50 ms ahead | 15-20x faster | 12-22x faster |
| Launch, configure and start at once | level | level |
| Restore until the guest answers | level; Node.js on Ubuntu up to 1.1x slower | up to 1.4x faster |
| Private memory of the monitor | 1.2x more | 1.7x more |

- The short standstill uses `PUT /snapshot/prepare`, an addition to Firecracker's API that copies memory while the VM runs. It needs `track_dirty_pages`.
- First use of free memory needs huge pages on the host (`transparent_hugepage` at `madvise` or `always`).
- `InstanceStart` is fast because BloodVM builds the VM as soon as it is configured. That helps those who configure VMs ahead of time.
- Both machines run KVM nested, inside a virtual machine. Bare metal has not been measured, and gains that come from fewer VM exits should be smaller there.

[docs/benchmarks.md](docs/benchmarks.md) has the method and all results. To measure the start of a VM on your own Linux machine, with [Firecracker's release](https://github.com/firecracker-microvm/firecracker/releases/tag/v1.19.0), a C compiler and Python 3:

```sh
tests/compare.sh path/to/bloodvm path/to/firecracker
```

## Building

On Linux, or on a Mac with Apple silicon. Building for Linux also needs Clang.

```sh
tools/setup.sh                 # Blood and Zig, into .toolchain
export PATH="$PWD/.toolchain/blood/bin:$PATH"
tools/build-linux.sh x86_64    # static Linux programs, or aarch64
tools/build-mac.sh             # for macOS, on a Mac
```

## Usage

```sh
bloodvm --no-api --config-file vm.json     # start a VM from a file
bloodvm --api-sock /tmp/bloodvm.sock       # or configure it through the API
```

The API is Firecracker's: see [its documentation](https://github.com/firecracker-microvm/firecracker/blob/v1.19.0/docs/getting-started.md).

## Documentation

- [Architecture](docs/architecture.md)
- [Status and tests](docs/status.md)
- [Benchmarks](docs/benchmarks.md)
- [Notes on Blood](docs/blood-notes.md)

## License

[MIT](LICENSE)
