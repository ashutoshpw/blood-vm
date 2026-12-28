#!/usr/bin/env python3
"""Checks the x86-64 constants in host/ and vmm/x86/ against the kernel's own
headers, by compiling a C file of static assertions. Runs nothing."""
import pathlib, re, subprocess, sys, tempfile

root = pathlib.Path(__file__).resolve().parent.parent
source = {}
for name in ["host/kvm.blood", "host/kvm_x86.blood", "vmm/x86/boot.blood", "vmm/x86/kernel.blood", "vmm/x86/cpu_state.blood"]:
    source[name] = (root / name).read_text()
values = {}
for text in source.values():
    for name, expr in re.findall(r"^(?:pub )?const (\w+): \w+ = ([^/\n]+)", text, re.M):
        values[name] = expr.strip().replace("_", "") if re.fullmatch(r"[0-9a-fxA-F_]+", expr.strip()) else expr.strip()

def off(struct, field): return f"offsetof(struct {struct}, {field})"

checks = {name: name for name in values
          if name.startswith("KVM_") and "ARM" not in name}
checks |= {
    "CAP_EXCEPTION_PAYLOAD": "KVM_CAP_EXCEPTION_PAYLOAD", "CAP_PMU_CAPABILITY": "KVM_CAP_PMU_CAPABILITY",
    "PMU_CAP_DISABLE": "KVM_PMU_CAP_DISABLE", "PIT_SPEAKER_DUMMY": "KVM_PIT_SPEAKER_DUMMY",
    "SYS_ARCH_PRCTL": "SYS_arch_prctl", "ARCH_GET_XCOMP_SUPP": "ARCH_GET_XCOMP_SUPP",
    "ARCH_REQ_XCOMP_GUEST_PERM": "ARCH_REQ_XCOMP_GUEST_PERM",
    "EXIT_IO": "KVM_EXIT_IO", "EXIT_MMIO": "KVM_EXIT_MMIO", "EXIT_INTR": "KVM_EXIT_INTR",
    "RUN_EXIT_REASON": off("kvm_run", "exit_reason"), "RUN_IMMEDIATE_EXIT": off("kvm_run", "immediate_exit"),
    "RUN_IO_DIRECTION": off("kvm_run", "io.direction"), "RUN_IO_COUNT": off("kvm_run", "io.count"),
    "RUN_IO_DATA_OFFSET": off("kvm_run", "io.data_offset"), "RUN_MMIO_DATA": off("kvm_run", "mmio.data"),
    "SREGS_WORDS * 8": "sizeof(struct kvm_sregs)",
    "SREGS_GDT * 8": off("kvm_sregs", "gdt"), "SREGS_IDT * 8": off("kvm_sregs", "idt"),
    "SREGS_CR0 * 8": off("kvm_sregs", "cr0"), "SREGS_CR3 * 8": off("kvm_sregs", "cr3"),
    "SREGS_CR4 * 8": off("kvm_sregs", "cr4"), "SREGS_EFER * 8": off("kvm_sregs", "efer"),
    "SETUP": off("boot_params", "hdr"), "SETUP_MAX": "sizeof(struct setup_header)",
    "SETUP_JUMP": off("boot_params", "hdr.jump") + " + 1", "SETUP_MAGIC": off("boot_params", "hdr.header"),
    "SETUP_VERSION": off("boot_params", "hdr.version"), "SETUP_LOADFLAGS": off("boot_params", "hdr.loadflags"),
    "SETUP_CODE32": off("boot_params", "hdr.code32_start"), "SETUP_XLOADFLAGS": off("boot_params", "hdr.xloadflags"),
    "SETUP_PREFERRED": off("boot_params", "hdr.pref_address"), "SETUP_INIT_SIZE": off("boot_params", "hdr.init_size"),
    "LOADED_HIGH": "LOADED_HIGH", "XLF_KERNEL_64": "XLF_KERNEL_64",
    "E820_RAM": "1", "E820_RESERVED": "2",
}
# Layouts that the code spells out as word indexes or literal offsets.
literal = {
    "16*8 ": off("kvm_regs", "rip"), "17*8": off("kvm_regs", "rflags"), "1*8": off("kvm_regs", "rbx"),
    "4*8": off("kvm_regs", "rsi"), "6*8": off("kvm_regs", "rsp"), "7*8": off("kvm_regs", "rbp"), "18*8": "sizeof(struct kvm_regs)",
    "0": off("kvm_sregs", "cs"), "3*8": off("kvm_sregs", "ds"), "15*8": off("kvm_sregs", "ss"), "18*8 ": off("kvm_sregs", "tr"),
    "24": "sizeof(struct kvm_segment)", "8": off("kvm_segment", "limit"), "12": off("kvm_segment", "selector"),
    "14": off("kvm_segment", "type"), "15": off("kvm_segment", "present"), "16": off("kvm_segment", "dpl"),
    "17": off("kvm_segment", "db"), "18": off("kvm_segment", "s"), "19": off("kvm_segment", "l"), "20": off("kvm_segment", "g"),
    "8 ": off("kvm_dtable", "limit"), "52*8": "sizeof(struct kvm_fpu)", "16*8": off("kvm_fpu", "fcw"), "51*8": off("kvm_fpu", "mxcsr"),
    "128*8": "sizeof(struct kvm_lapic_state)", "13*8": "sizeof(struct kvm_enable_cap)", "8  ": off("kvm_enable_cap", "args"),
    "8*8": "sizeof(struct kvm_pit_config)", "49*8": "sizeof(struct kvm_msr_filter)", "8   ": off("kvm_msr_filter", "ranges"),
    "3*8 ": "sizeof(struct kvm_msr_filter_range)", "4 ": off("kvm_msr_filter_range", "nmsrs"), "8    ": off("kvm_msr_filter_range", "base"),
    "16 ": off("kvm_msr_filter_range", "bitmap"), "3": "(KVM_MSR_FILTER_READ | KVM_MSR_FILTER_WRITE)",
    "5*8": "sizeof(struct kvm_cpuid_entry2)", "8     ": "sizeof(struct kvm_cpuid2)", "12 ": off("kvm_cpuid_entry2", "eax"),
    "24 ": off("kvm_cpuid_entry2", "edx"), "8      ": "sizeof(struct kvm_msrs)", "16  ": "sizeof(struct kvm_msr_entry)",
    "0x70": off("boot_params", "acpi_rsdp_addr"), "0x1e8": off("boot_params", "e820_entries"),
    "0x1fe": off("boot_params", "hdr.boot_flag"), "0x210": off("boot_params", "hdr.type_of_loader"),
    "0x218": off("boot_params", "hdr.ramdisk_image"), "0x21c": off("boot_params", "hdr.ramdisk_size"),
    "0x228": off("boot_params", "hdr.cmd_line_ptr"), "0x230": off("boot_params", "hdr.kernel_alignment"),
    "0x238": off("boot_params", "hdr.cmdline_size"), "0x2d0": off("boot_params", "e820_table"),
    "20 ": "sizeof(struct boot_e820_entry)", "0x1000": "sizeof(struct boot_params)", "1": "KVM_CPUID_FLAG_SIGNIFCANT_INDEX",
    "24  ": "offsetof(struct kvm_irq_level, level) * 6",
}

def number(name):
    "The value of a constant, following names in its expression."
    expr = values[name]
    while re.search(r"[A-Z][A-Z0-9_]{2,}", expr): expr = re.sub(r"[A-Z][A-Z0-9_]{2,}", lambda m: f"({values[m[0]]})", expr)
    return eval(expr, {})

lines = ["#include <stddef.h>", "#include <linux/kvm.h>", "#include <asm/bootparam.h>", "#include <asm/prctl.h>", "#include <sys/syscall.h>"]
for ours, theirs in checks.items():
    name, _, scale = ours.partition(" * ")
    lines.append(f'_Static_assert({number(name)}ull * {scale or 1} == ({theirs}), "{ours}");')
for ours, theirs in literal.items(): lines.append(f'_Static_assert(({ours.strip()}) == ({theirs}), "{theirs}");')
with tempfile.TemporaryDirectory() as d:
    c = pathlib.Path(d, "abi.c"); c.write_text("\n".join(lines) + "\n")
    done = subprocess.run([str(root / ".toolchain/zig/zig"), "cc", "--target=x86_64-linux-musl", "-c", str(c), "-o", str(c.with_suffix(".o"))])
if done.returncode: sys.exit("FAIL")
print(f"PASS: {len(checks) + len(literal)} constants and offsets agree with the kernel headers")
