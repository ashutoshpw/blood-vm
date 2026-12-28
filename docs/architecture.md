# How BloodVM runs a microVM

## Where Firecracker fits

BloodVM and Firecracker are separate implementations of the VMM layer. A Linux deployment chooses one monitor for each microVM.

```text
Existing deployment     API client  →  Firecracker  →  KVM  →  hardware
BloodVM deployment      API client  →  BloodVM      →  KVM  →  hardware
```

The arrows trace control from the client to the host. The guest runs under the selected monitor. The client can reuse supported API calls because BloodVM implements the request handlers itself.

1. [The API parser](../vmm/api/request.blood) maps `InstanceStart` to BloodVM’s internal `Start` action.
2. [The boot path](../bloodvm/boot.blood) calls `host.Hypervisor.create_vm`. Staging can complete this step before the start request arrives.
3. [The Linux backend](../host/kvm.blood) issues `KVM_RUN` on a vCPU file descriptor. On Apple silicon Macs, the [macOS backend](../host/hvf.blood) calls Hypervisor.framework.

The [monitor package](../bloodvm/package.blood) depends on `vmm` and `host`. The [Linux archive](../tools/package.sh) ships BloodVM’s own monitor, jailer and seccomp compiler. [Test setup](../tools/fetch-x86.sh) downloads upstream Firecracker separately for comparisons. The [compatibility table](status.md#firecracker-and-bloodvm) covers the limits of reusing clients and artifacts.

## Process and packages

Each microVM has one monitor process. The main thread handles host events, and each virtual CPU (vCPU) has a thread that runs guest code. The threads share a reference-counted `Board` with a separate lock for each device.

| Package | Responsibility |
| --- | --- |
| [vmm](../vmm/) | Device models, virtio transport, device tree, configuration, API parsing and the metadata service (MMDS). The package declares `caps: []` and has no foreign function interface. |
| [host](../host/) | Hypervisor calls, guest memory mappings, disks, tap interfaces and sockets |
| [bloodvm](../bloodvm/) | Command line, VM lifecycle, API server and thread coordination |

## Trust boundary

Treat every guest-provided address, length, header and ring index as untrusted. Read each field once, validate that value and use the validated copy. A broken virtqueue must set `NEEDS_RESET` without trapping the monitor.

Device models access guest addresses through `vmm.Ram`. For disk I/O, they pass guest memory segments to `vmm.Disk`. The host layer translates segments into pointers the kernel can use directly. This avoids an intermediate copy and keeps host pointers out of device models. Tests can substitute `vmm.Ram.Memory`.

## Startup

`host.Hypervisor` provides a common interface to Linux KVM and Apple’s Hypervisor.framework. A Mac can also boot a Linux guest with nested KVM to test the Linux backend alongside Firecracker.

For API-driven boots, BloodVM moves some work ahead of `InstanceStart`.

1. While the API waits, `create_blank` tries to create an empty KVM VM. This absorbs the cost of activating KVM across the host’s CPUs.
2. Once a kernel is configured and the API has been quiet for 2 ms, BloodVM builds the VM and reads the kernel into guest memory. Mapping the kernel image directly made boots eight times slower in nested KVM tests.
3. A configuration change discards the staged VM. If staging failed, the start request retries and reports any error.
4. When staging succeeds, `InstanceStart` sends the boot vCPU its entry point.

An idle monitor can therefore hold an empty VM, and a configured one can already hold the kernel. This explains why [startup benchmarks](benchmarks.md) measure both the start request and the entire launch.

Follow `Control.await_start` in [control.blood](../bloodvm/control.blood) and `run_vm` in [boot.blood](../bloodvm/boot.blood). [staging.sh](../tests/staging.sh) exercises this path.

## Threads and device I/O

The main loop, `attend` in [boot.blood](../bloodvm/boot.blood), watches vCPU reports, the console, the API socket, network interfaces and vsock descriptors. To interrupt a vCPU, enqueue the command in its inbox before sending the wake-up signal. The inbox preserves the command even if signals arrive early or more than once.

`vmm.virtio.Device` manages registers, features and queues. A register write returns an `Event`. The board routes it to the device model, which declares the services it needs.

Most requests run on the vCPU that notified the device. This avoids a thread switch, but synchronous disk I/O blocks that vCPU.

### Network batching

In early tests, transmitting on the vCPU was about ten times slower than Firecracker. Now an `ioeventfd` wakes the main thread so it can batch frames while the guest continues running.

[`tend_net`](../bloodvm/nic.blood) polls both directions until 30 µs pass without a frame. It yields to other devices after at most 1 ms. The guest receives transmit completions after a 10 µs gap, when half a ring has accumulated, or alongside a received frame. Each burst can cost up to 30 µs of extra host CPU time.

### Device registers

On KVM, [`host.Panel`](../host/panel.blood) mirrors virtio registers into a read-only guest page. Reads can then avoid a VM exit. The kernel also handles the common interrupt acknowledgement, a write of `1`. Without these optimizations, a small request can spend more time on two exits than on the I/O itself.

The trade-offs are measurable. Register writes took 2–8 µs longer under nested virtualization. After the common acknowledgement, the queue bit in `InterruptStatus` stays set, so a driver handling a configuration change also checks its queues.

Guests map registers uncached. [clean.c](../host/clean.c) provides the cache maintenance instruction needed to make changes visible. Backends without this optimization use ordinary exits.

## Snapshot files

A snapshot pairs a state file with guest memory. The state header identifies the format, version, platform and checksum. Restore rebuilds the board from the saved configuration, rejects incompatible state and maps the memory file on demand. Existing vsock connections end when the snapshot is taken.

When adding a device, update both `Board.save_devices` and `Board.restore` in [board_state.blood](../bloodvm/board_state.blood). Otherwise the device loses its state on restore.

| Snapshot type | Meaning of a hole in the memory file | How BloodVM writes it |
| --- | --- | --- |
| `Full` | The page contains zeros | Skip untouched pages and leave zero pages sparse. Use `fallocate` to punch holes in reused files. |
| `Diff` | Keep the previous contents | With tracking enabled, combine KVM’s guest writes with the monitor’s `Region.note` records. Write changed pages even when they now contain zeros. |

**Keep a separate known-good snapshot.** [Snapshot creation](../bloodvm/snapshot.blood) writes state, then memory, then synchronizes the drives. Reusing the same paths can leave an inconsistent pair if a later step fails.

### Restore order and clocks

On x86-64, [kvm_x86_state.blood](../host/kvm_x86_state.blood) restores CPUID first because it determines which state KVM accepts. Registers, local APIC, model-specific registers and pending events follow. All vCPUs must be ready before restoring the I/O APIC, timer and devices. Add any new guest-visible model-specific register to [cpu_save.blood](../vmm/x86/cpu_save.blood).

Arm64 restores the interrupt controller before the vCPUs become busy. KVM rejects GIC state while a vCPU is busy.

On x86-64, clocks are set at resume. vCPU 0 establishes the timestamp counter and KVM clock together. Other vCPUs follow, and each sets its deadline timer after its counter.

With `clock_realtime`, BloodVM advances both clocks by the elapsed wall time between the saving and loading hosts. Keep their clocks synchronized. If the loading host’s clock predates the save, BloodVM applies no adjustment. Firecracker delegates this to KVM and can reject a restore when KVM provided no wall time at save.

### Prepare a snapshot while the guest runs

This BloodVM extension requires Linux KVM and `track_dirty_pages`. It reduces the final pause by copying most memory ahead of time.

1. Send `PUT /snapshot/prepare` with `{"mem_file_path":"memory"}`. Keep the connection open until the request completes.
2. Pause the VM with `PATCH /vm` and `{"state":"Paused"}`.
3. Send `PUT /snapshot/create` with `{"snapshot_type":"Diff","snapshot_path":"state","mem_file_path":"memory"}`. **Use the same memory file.** The client must preserve this association.
4. Copy the guest disks while the VM is paused. Resume with `PATCH /vm` and `{"state":"Resumed"}`.

Each round briefly pauses the guest to collect dirty pages. Devices mark pages before writing them, so collecting marks during a write could miss a change. Copying proceeds while the guest runs. A page changed during the copy is eligible for the next round. The first write to each page after a round incurs a fault.

[prepare.blood](../bloodvm/prepare.blood) runs up to five rounds. After the first round, it stops when a round copies at most 8 MiB or more than half the previous round’s bytes. [`host.Copy`](../host/memory_file.blood) processes up to 4 MiB per step, allowing API and network work between steps. With synchronization enabled, writeback starts during the copy.

BloodVM rejects snapshot creation while preparation is active. Disconnecting or closing the sending side cancels preparation. On failure it marks pages from recorded rounds dirty again. If dirty-page collection or vCPU resume fails, take a fresh full snapshot before relying on another differential backup.

### Sparse files and huge pages

For a full snapshot, `mincore` identifies resident pages. When the host uses swap, BloodVM consults `/proc/self/pagemap` to distinguish untouched pages from swapped-out data. Without access to that information, as in a jail, it may need to read every page.

On `tmpfs`, reading a mapped hole can allocate storage permanently. A restored VM keeps the backing file open so it can skip untouched holes during later snapshots. Small holes can still fill when the guest accesses them. Let the monitor own its `tmpfs` backing file. Without ownership or write access, `mincore` may report every page as resident.

`Memory.map_file` maps up to 256 of the longest aligned runs of empty 2 MiB blocks as fresh private memory. Other runs remain file-backed. On a host that grants transparent huge pages, one fault can then cover 2 MiB instead of 512 separate 4 KiB pages. Touching only a few bytes can still allocate the whole block.

Dirty tracking or `"huge_pages":"None"` selects small pages for these regions. Older files without holes still load. Memory freed by a guest may contain nonzero data and therefore still occupy disk space.

### Working sets

Use a working set when clones repeatedly access the same pages after restore. Each clone gets private copies of the listed written pages, even if it never uses them. Record only the work each clone will repeat.

1. Restore a file-backed VM on Linux and run the representative workload.
2. While the VM is running or paused, send `PUT /snapshot/working-set` with `{"path":"pages"}`.
3. Include `"working_set_path":"pages"` in the next `PUT /snapshot/load` request for that snapshot.

The host reads listed pages in batches. For a 2 MiB block with at least half its pages written, BloodVM can copy the block into a huge page before answering the load request. The threshold limits memory amplification. In one experiment, a threshold of 16 pages turned 3 MB of writes into 52 MB of private memory.

The boot vCPU thread copies other written pages before entering the guest. It checks for commands between 2 MiB chunks. Resume can proceed on other vCPUs during that work. Read-only pages need only prefetching.

Recording uses `/proc/self/pagemap` to distinguish private copies from file-backed pages. Nearby cached pages can inflate the read count. A recording made after loading a list also includes pages prepared by that list. Record outside a jail and supply the resulting file inside it.

[working_set.blood](../vmm/working_set.blood) checks file size and page ranges. Invalid lists trigger a warning and are ignored. A valid but poorly matched list can waste up to a guest’s worth of memory and copying time. The snapshot file supplies the actual bytes. `Uffd` supports neither recording nor applying a list.
