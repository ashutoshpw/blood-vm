# BloodVM and Firecracker benchmarks

Each run used one of two independent monitors to run the guest. The Firecracker binary is needed only for the comparison.

The clearest improvements in these tests were shorter guest pauses during snapshots, smaller snapshot files and faster first writes to empty memory after restore. End-to-end startup and application restore times were generally similar. BloodVM used more private monitor memory in most configurations.

**All results use nested KVM.** The tests alternated BloodVM and the official Firecracker 1.19.0 binary on the same host with the same guest and seccomp enabled. Neither bare-metal nor Intel hosts were measured. Nested virtualization makes VM exits particularly expensive, so improvements from avoiding exits may be smaller on bare metal.

Jump to [x86-64](#x86-64) or [arm64](#arm64). Unless specified otherwise, ranges show the lowest and highest round medians. A comma between timings separates rounds or the two cases named in the row.

## Reproduce the startup comparison

On Linux with write access to `/dev/kvm`, install Python 3 and a C compiler. From the repository root, pass the paths to both binaries.

```sh
tests/compare.sh path/to/bloodvm path/to/firecracker
```

The script takes about 30 seconds. It measures the first byte emitted by guest code in two scenarios.

- **Staged startup** waits 50 ms after configuration before timing `InstanceStart`. BloodVM can [build the VM during that interval](architecture.md#startup).
- **End-to-end startup** starts timing at process launch and sends the configuration and start requests immediately.

See [test setup](status.md#checks) for the other suites.

## How to read the snapshot results

A **prepared snapshot** uses [`PUT /snapshot/prepare`](architecture.md#prepare-a-snapshot-while-the-guest-runs) while the guest runs, then finishes with a `Diff` to the same file while paused. A **full snapshot** copies memory during the pause. The longest guest pause and total snapshot duration measure different costs.

For both architectures, `tests/live.sh 9` uses a 512 MiB guest with 200 MiB populated. With dirty tracking enabled, it writes to random pages in a 64 MiB region at three rates, from idle to maximum throughput. The guest reports its longest pause, including any pauses during preparation. First snapshots are single measurements at each rate. Subsequent results use the median of nine snapshots of one VM per rate.

## x86-64

The December 27, 2026 runs used a cloud VM with four shared AMD EPYC 9355P vCPUs, 8 GB of memory, Ubuntu 24.04 and Linux 7.0. Other tenants can affect timings. [Raw x86-64 results](results/2026-12-27-x86_64)

### Startup and memory

| Measure | BloodVM | Firecracker | Comparison |
| --- | --- | --- | --- |
| Staged `InstanceStart` to first instruction, 36 MB kernel | 0.8-1.0 ms | 14-15 ms | 15-20× faster |
| Launch through first instruction, 36 MB kernel | 14-15 ms | 16-18 ms | similar overall, tied in `compare.sh` |
| Launch from config file, 4 KB kernel | 2.4-4.8 ms | 2.1-4.3 ms | similar |
| Private memory per monitor | 323 kB | 261 kB | 1.2× as much |

### Device I/O

| Measure | BloodVM | Firecracker | Comparison |
| --- | --- | --- | --- |
| Read 4 KiB | 31 µs | 52 µs | 1.7× faster |
| Write 4 KiB | 35 µs | 49 µs | 1.4× faster |
| Read 1 MiB into contiguous memory | 140 µs | 171 µs | 1.2× faster |
| Read 1 MiB into scattered pages | 209 µs | 718 µs | 3.4× faster |
| Ping | 49 µs | 83 µs | 1.7× faster |
| Smallest frames sent | 437,000/s | 282,000/s | 1.6× faster |
| Smallest frames received | 430,000/s | 419,000/s | similar |
| Vsock round trip | 101 µs | 99 µs | similar |
| Vsock connection, from the guest or the host | 309, 134 µs | 367, 158 µs | 1.2× faster, within the noise |
| Device register read | 0.3 µs | 10 µs | no exit |
| Device register write | 11 µs | 10 µs | slower |

With 32 outstanding disk requests, Firecracker’s throughput varied fourfold between rounds. That variation made a comparison unreliable.

### Restore of small guests

`tests/bench-restore.sh 30` measured the time from `PUT /snapshot/load` to guest output over 18 rounds.

| Measure | BloodVM | Firecracker | Comparison |
| --- | --- | --- | --- |
| Load to first byte, bare loop, 128 MiB | 6.5-11.6 ms | 8.1-13.7 ms | about 1.2× faster overall, varies by round |
| Load to first byte, bare loop, 512 MiB | 6.4-13.6 ms | 7.5-16.9 ms | about 1.2× faster overall, varies by round |
| Load to shell output, 128 and 512 MiB | 10.2-28.0 ms | 10.1-34.7 ms | similar across noisy rounds |

For each bare-loop size, BloodVM had the lower median in 17 of 18 rounds. The ratios use the median of the per-round ratios. Across all cases, including Linux, p95 ranged from 10–48 ms for BloodVM and 15–55 ms for Firecracker.

Six additional rounds are absent from the logs. Three overlapped another test suite, with similar 512 MiB results, and three repeated the initial checks. Including them, BloodVM had the lower median in 22 of 24 rounds at 128 MiB and 21 of 24 at 512 MiB.

### Snapshots of a Linux guest

`tests/bench-restore.sh 11` used a 512 MiB guest with 113 MiB in use, transparent huge pages set to `madvise` and files on `tmpfs` unless specified. See the [first run](results/2026-12-27-x86_64/bench-snapshots.txt) and [four rounds with fresh snapshots](results/2026-12-27-x86_64/bench-snapshots-again.txt).

| Measure | BloodVM | Firecracker | Comparison |
| --- | --- | --- | --- |
| First write to 256 MiB free at snapshot time | 0.50-0.59 s | 3.70-3.73 s | 6-7× faster |
| Full snapshot to a new file | 33-41 ms | 121-137 ms | 3-4× faster |
| Full snapshot over an existing file | 15-20 ms | 55-57 ms | 3-4× faster |
| Full snapshot to a new ext4 file | 163-220 ms | 564-670 ms | 3× faster |
| Snapshot disk usage | 114 MiB | 512 MiB | 4.5× smaller |
| Load to API response | 3.1-4.3 ms | 2.9-3.6 ms | similar, or up to 1.4× slower |
| Load to guest response | 26-35 ms | 33-35 ms | similar |
| 800 scattered runs of 2–3 pages, one third written | 61-69 ms | 66-71 ms | similar |
| Write 16 MiB of previously used memory | 212-215 ms | 211-214 ms | similar |
| Idle clone memory including proportional file share (PSS) | 1.9 MB | 2.0 MB | similar |

**Working sets trade memory for faster repeated access.** With an exact match, writing 16 MiB took 5.6 ms. With a cold ext4 cache, the first three workload steps together took 0.25 s, compared with 0.72 s for either monitor without a list. Pages outside the list saw no benefit.

The API response took 8 ms instead of 4 ms with a warm cache and 150 ms instead of 10 ms with a cold cache. Private memory per idle clone grew from 0.8 MB to 25 MB.

A continuously printing 128 MiB shell guest illustrates timing variability. On either monitor, its first byte arrived after about 4 ms or 57 ms depending on when the snapshot was taken. Restoring one snapshot repeatedly can produce an apparent 15× difference.

### Busy guest pauses

[Guest pause measurements on x86-64](results/2026-12-27-live/x86_64.txt)

| Snapshot | BloodVM, prepared | BloodVM, `Full` | Firecracker, `Full` |
| --- | --- | --- | --- |
| First snapshot | 24-27 ms | 104-131 ms | 299-323 ms |
| Subsequent snapshots | 5.0-8.6 ms | 87-95 ms | 147-156 ms |
| First snapshot on ext4 | 24-30 ms | 254-359 ms | 756-972 ms |
| Subsequent snapshots on ext4 | 11-22 ms | 239-328 ms | 492-656 ms |

For a VM snapshotted once, use the first row. KVM reporting every page as dirty accounted for most of the first prepared pause. The complete operation took 0.11–0.14 s on `tmpfs` and 0.24–0.37 s on ext4.

Every prepared memory image matched a full copy from the same instant, even with up to 29,030 pages changed during preparation. Firecracker can shorten subsequent pauses with differential snapshots, which must be merged with a base. Some guest serial reports were lost, producing misleading near-zero minima.

### Python and Node.js services on Ubuntu

Build the image with `tests/workload/image.sh` and run `tests/workload/run.py KERNEL IMAGE 25 BLOODVM FIRECRACKER`. The Ubuntu 24.04 guest had two vCPUs and 512 MiB of RAM. It served Python with NumPy and Node.js from files on `tmpfs`.

Each value is a median from one of [two rounds](results/2026-12-27-workload/x86_64.txt), with 25 runs per round or three for cold starts. All responses passed validation, including after restore.

| Measure | BloodVM | Firecracker | Comparison |
| --- | --- | --- | --- |
| Longest Python client wait during a prepared snapshot | 26, 32 ms | not available | 4-4.6× shorter than Firecracker's `Full` |
| Longest Python client wait during a full snapshot | 62, 67 ms | 121, 123 ms | 1.8-2× shorter |
| Full snapshot disk usage | 162 MiB | 512 MiB | 3.2× smaller |
| Cold start until Python answers | 1.17, 1.18 s | 1.12, 1.23 s | similar |
| Cold start until Node.js answers | 1.14, 1.24 s | 1.18, 1.22 s | similar |
| Restore until Python answers | 51, 55 ms | 49, 53 ms | similar |
| Restore until Node.js answers | 69, 69 ms | 61, 69 ms | similar, or 1.1× slower |

Without a snapshot, clients waited 3–4 ms on either monitor. Four earlier rounds, excluded after fixing a Python service delay, showed Node.js restoring 1.04–1.4× slower on BloodVM. The evidence supports shorter snapshot pauses but no consistent application restore advantage.

## arm64

The December 26, 2026 baseline used both monitors inside one Linux VM on an Apple M5 MacBook Air with no competing workload. [Raw arm64 baseline](results/2026-12-26)

### Startup and restore

Run `tests/bench.sh 30` and `tests/bench-restore.sh 30`.

| Measure | BloodVM | Firecracker | Comparison |
| --- | --- | --- | --- |
| Staged `InstanceStart` to first instruction, 36 MB kernel | 0.75-1.1 ms | 14-18 ms | 12-22× faster |
| Launch through first instruction, 36 MB kernel | 3.8-5.8 ms | 4.1-4.5 ms | similar medians, higher BloodVM p95 (10–11 ms vs 5–8 ms) |
| Launch from config file, 4 KB kernel | 0.8-1.9 ms | 0.8-1.9 ms | similar |
| Load to first byte, bare loop, 128 MiB | 1.1 ms | 1.5 ms | 1.4× faster |
| Load to first byte, bare loop, 512 MiB | 1.2 ms | 2.1 ms | 1.8× faster, varies |
| Load to shell output, 128 MiB | 14.6 ms | 15.2 ms | similar |
| Load to shell output, 512 MiB | 14.6 ms | 14.9 ms | similar |

The 50 ms wait may also have slowed Firecracker on this machine. A minimal C program issuing the required KVM calls reached its first guest instruction in 0.9 ms. A restored Linux guest took about 400 page faults before printing, each expensive under nested KVM.

### Memory

Six rounds measured ten monitors at a time, each with an idle 128 MiB guest. Add the guest’s memory to the private monitor cost. BloodVM’s 2.1 MB of program code is shared.

| Measure | BloodVM | Firecracker |
| --- | --- | --- |
| Private memory without an incidental huge page | 272 kB | 164 kB |
| Private memory with one huge page | 2.3 MB | 2.2 MB |
| Processes allocated a huge page with `transparent_hugepage/enabled` set to `always` | 9 of 60, between 0 and 7 of 10 per round | 52 of 60 |

With `always`, BloodVM received fewer huge pages and used less memory on average. With `madvise`, BloodVM used more.

### Snapshots of a Linux guest

`tests/bench-restore.sh 11` used a 512 MiB guest with 112 MiB in use. Files were on `tmpfs` unless specified. The laptop was shared during these runs, so interpret small differences cautiously. The [raw snapshot results](results/2026-12-27-snapshots/bench-restore.txt) also include an older BloodVM build.

| Measure | BloodVM | BloodVM with working set | Firecracker 1.19 |
| --- | --- | --- | --- |
| Full snapshot to a new file, three rounds | 14-16 ms | n/a | 44-47 ms |
| Full snapshot on ext4, four rounds | 25-99 ms | n/a | 68-384 ms |
| Snapshot disk usage | 112 MiB | n/a | 512 MiB |
| Load to API response | 0.7 ms | 2.5 ms | 1.2 ms |
| Load to API response, cold ext4 cache | 1.8 ms | 21 ms | 3.6 ms |
| Load to guest response | 19 ms | 13 ms | 26 ms |
| Load to guest response, cold ext4 cache | 31 ms | 32 ms | 42 ms |
| Resume to guest response, resuming 100 ms after load | 28 ms | 18 ms | 30 ms |
| 800 scattered runs of 2–3 pages, one third written | 62 ms | 57 ms | 65 ms |
| Scattered accesses outside the recorded working set | 62 ms | 61 ms | 62 ms |
| Write 16 MiB of previously used memory | 136 ms | 6.0 ms | 124 ms |
| Write 256 MiB of free memory | 229 ms | 115 ms | 2016 ms |
| Private memory per idle clone | 0.5 MB | 27 MB | 2.8 MB |
| Load to shell output, 128 MiB guest | 16 ms | 9 ms | 16 ms |

**The working-set column models an exact match** except for the row explicitly accessing other pages. Unmatched accesses used 5.8 MB of private memory instead of 3.2 MB with little speedup. Idle clones still pay for the recorded pages.

BloodVM copies dense blocks before answering the API and defers scattered pages. With 255 listed pages per 512, [deferring the scattered copies](results/2026-12-27-snapshots/resume-with-list.txt) reduced API latency from 24–25 ms to 0.8–0.9 ms. See [other working-set experiments](results/2026-12-27-snapshots/working-set-variants.txt).

Disk activity strongly affected ext4 results. BloodVM was slower in two of four full-snapshot rounds, at 95 vs 68 ms and 99 vs 92 ms.

### Busy guest pauses

[Guest pause measurements on arm64](results/2026-12-27-live/arm64.txt)

| Snapshot | BloodVM, prepared | BloodVM, `Full` | Firecracker, `Full` |
| --- | --- | --- | --- |
| First snapshot | 1.6-4.4 ms | 33-41 ms | 71-214 ms |
| Subsequent snapshots | 1.9-2.1 ms | 31-32 ms | 52-54 ms |

The guest saw gaps of 1–8 ms even without a snapshot. A 2 ms pause falls within that baseline.

### Device I/O

`tests/bench-io.sh 5` reports medians across five boots per monitor. Disk requests used `O_DIRECT` in the guest and hit the host page cache.

| Measure | BloodVM | Firecracker | Comparison |
| --- | --- | --- | --- |
| Read 4 KiB, one at a time | 108 µs | 171 µs | 1.6× faster |
| Write 4 KiB, one at a time | 109 µs | 172 µs | 1.6× faster |
| Read 4 KiB, 32 at a time | 170,000/s | 106,000/s | 1.6× faster |
| Write 4 KiB, 32 at a time | 171,000/s | 107,000/s | 1.6× faster |
| Read 1 MiB into contiguous memory | 139 µs | 207 µs | 1.5× faster |
| Read 1 MiB into scattered pages | 258 µs | 1464 µs | 5.7× faster |
| Vsock, first round trip on a connection | 420 µs | 441 µs | similar |
| Vsock round trip | 151 µs | 206 µs | 1.4× faster |
| Vsock connection from the guest | 213 µs | 385 µs | 1.8× faster |
| Vsock connection from the host | 302 µs | 457 µs | 1.5× faster |
| Ping | 105 µs | 171 µs | 1.6× faster |
| Smallest frames sent | 1,820,000/s | 298,000/s | 6.1× faster |
| Smallest frames received | 1,860,000/s | 1,500,000/s | 1.2× faster |
| Load of a device register | under 0.1 µs | 41 µs | no exit |
| Store to a device register | 45 µs | 41 µs | slower |
| An exit the kernel handles | 21 µs | 21 µs | same kernel code |

Firecracker’s PCI transport also avoids register accesses. These tests did not measure it.
