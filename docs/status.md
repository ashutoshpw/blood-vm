# Compatibility and test coverage

BloodVM targets Firecracker 1.19. Use this page to check whether a workload fits your host and to find the tests for it.

**Verified** means a test passed on the listed configuration. **Built** means the code compiled but the behavior still needs testing. Results describe the recorded test runs. They do not establish that BloodVM can safely run untrusted guests.

## Where it runs

| Host | Recorded coverage |
| --- | --- |
| macOS on Apple silicon | Verified with Hypervisor.framework |
| Linux arm64 | Verified with KVM inside a Linux VM on Apple silicon |
| Linux x86-64 | Verified with KVM inside an AMD virtual machine |

Bare-metal Linux on either architecture and Intel processors remain untested.

## Parity with Firecracker 1.19

| Area | Verified behavior and limits |
| --- | --- |
| Devices | Virtio MMIO block with the `Sync` engine, entropy and serial. Arm64 also has an RTC and power button. x86-64 has a keyboard controller. |
| Connectivity | Vsock, plus networking and rate limiters on Linux |
| Metadata | MMDS V1 and V2 on Linux. The macOS backend has no guest network for MMDS. |
| Memory | Balloon, persistent memory and hotplug, including API resizing, statistics and hinting. Linux supports `2M` and `Transparent` huge pages. |
| Control and diagnostics | API, logging and metrics. The recorded comparison found different answers for 17 of 312 requests. See [known differences](../tests/parity.expected). |
| Isolation | Jailer and seccomp. Use JSON filters from BloodVM’s `seccompiler`. Firecracker’s compiled filter format is incompatible. |

The network metrics count frames and bytes per interface. They omit queue events, missing buffers and tap write latency. Configuration errors use API bad-request wording. Serial output has no rate limit, and a stalled reader can lose output.

### Snapshots

| Capability | Coverage |
| --- | --- |
| `Full` and `Diff`, device state, overrides and file-backed memory | Verified on arm64 with both hypervisors and on x86-64 with KVM |
| Sparse full snapshots and preservation of holes in a clone’s backing file | Verified on arm64 with both hypervisors |
| Restoring empty regions with transparent huge pages | Verified on arm64 and x86-64 KVM |
| `Uffd` page fault handler | Verified on x86-64. Built on arm64, where the test kernel lacked `userfaultfd`. |
| `clock_realtime` | Verified on x86-64. BloodVM uses [host wall clocks](architecture.md#restore-order-and-clocks). Arm64 rejects the option. |
| Cross-host x86-64 restore, AMX, shadow stacks and TSC scaling | Built only. The single test host did not expose AMX or shadow stacks to guests. |

BloodVM adds two endpoints, both verified on arm64 and x86-64 KVM.

- [`PUT /snapshot/prepare`](architecture.md#prepare-a-snapshot-while-the-guest-runs) requires `track_dirty_pages`. macOS rejects it.
- [`PUT /snapshot/working-set`](architecture.md#working-sets) records a list outside the jail. A jailed VM can use an existing list.

## Unsupported features

- PCI, CPU templates, vhost-user, the `Async` block engine and GDB.
- Snapshots of guests started with `--nested`.
- Restore onto explicit 2 MiB huge pages or `SharedMemfd`. Automatic use of transparent huge pages for empty regions is a separate optimization.

## Checks

Run commands from the repository root after [setting up the toolchain](../README.md#build-from-source). Start with the unit tests.

```sh
blood test vmm
blood test host
```

### Linux with KVM

Use a dedicated test host. The suites need root or `sudo`, `tar` and `unshare`. **The huge-page and parity suites change the host’s huge-page reservation.** The x86-64 snapshot suite restores a 3.5 GiB guest and needs 8 GB of memory and 7 GB of disk.

Prepare the x86-64 assets and binaries once. The download uses about 60 MB in `.assets/x86_64`.

```sh
tools/fetch-x86.sh
PROGRAMS="bloodvm seccompiler jailer probe" tools/build-linux.sh x86_64
```

On the test host itself, run `tests/ci.sh kvm net`. To run the KVM suite remotely, replace `machine` with the SSH hostname.

```sh
ARCH=x86_64 LINUX_HOST="ssh root@machine" tests/kvm.sh
```

### Test directory

| Purpose | Commands or entry points |
| --- | --- |
| macOS guest boot | `tests/boot.sh`, `tests/bare.sh` |
| macOS API and staged startup | `tests/api.sh`, `tests/staging.sh` |
| Linux quickstart and console | `tests/quickstart.sh`, `tests/terminal.sh` |
| KVM devices and compatibility | `tests/kvm.sh`, `tests/net.sh`, `tests/parity.sh`, `tests/mmds.sh`, `tests/hugepages.sh` |
| Linux isolation | `tests/jailer.sh`, `tests/seccomp.sh` |
| Snapshots | `tests/snapshot.sh` on macOS, `tests/snapshot.sh kvm` on KVM |
| Firecracker comparisons | `tests/bench.sh`, `tests/bench-restore.sh`, `tests/bench-io.sh`, `tests/live.sh` |
| Ubuntu service workloads | `tests/workload/image.sh`, `tests/workload/run.py` |

See [benchmarks](benchmarks.md) for arguments and test conditions.

### Automated coverage

[CI](../.github/workflows/ci.yml) runs on pull requests and pushes to `main`. Linux x86-64 runs unit tests, terminal, KVM, network, seccomp, jailer, MMDS, snapshots and the packaged quickstart. Linux arm64 builds only. macOS builds and runs unit tests.

Run the arm64 guest suites manually. The standalone parity and huge-page suites also run outside the regular CI workflow.
