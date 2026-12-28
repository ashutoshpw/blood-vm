#!/usr/bin/env python3
"""Reads the low memory `x86dump` wrote the way a kernel and an ACPI
interpreter would, and compares it with what the machine should be."""
import re, struct, sys

kernel, low, out = open(sys.argv[1], "rb").read(), open(sys.argv[2], "rb").read(), open(sys.argv[3]).read()
u8 = lambda a: low[a]
def u(fmt, a, data=low): return struct.unpack_from("<" + fmt, data, a)
def want(what, got, expected):
    if got != expected: sys.exit(f"FAIL {what}: got {got!r}, expected {expected!r}")

RAM_SIZE, CPUS, INITRD, LINE = 5 << 30, 4, (0x8000000, 0x1234), b"console=ttyS0 quiet"
VIRTIO = [(0xc0001000 + i * 0x1000, 5 + i) for i in range(3)]

# The kernel file.
entry, end = map(int, re.search(r"entry (\d+) \S+ (\d+)", out).groups())
pieces = [tuple(map(int, m)) for m in re.findall(r"piece (\d+) (\d+) (\d+)", out)]
pvh = None
if kernel[:4] == b"\x7fELF":
    e_entry, phoff = u("QQ", 24, kernel); n = u("H", 56, kernel)[0]
    loads = []
    for i in range(n):
        kind, _, offset, _, paddr, filesz, memsz, _ = u("IIQQQQQQ", phoff + 56 * i, kernel)
        if kind == 1: loads.append((paddr, offset, filesz, memsz))
        if kind == 4:
            at = offset
            while at < offset + filesz:
                namesz, descsz, note = u("III", at, kernel)
                name = kernel[at + 12:at + 12 + namesz]; desc = at + 12 + (namesz + 3 & ~3)
                if name == b"Xen\0" and note == 18: pvh = u("I", desc, kernel)[0]
                at = desc + (descsz + 3 & ~3)
    want("segments", pieces, [l[:3] for l in loads if l[2]])
    want("end", end, max(l[0] + l[3] for l in loads))
    want("entry", entry, pvh or e_entry)
else:
    start = (kernel[0x1f1] + 1) * 512
    want("segments", pieces, [(0x100000, start, len(kernel) - start)]); want("entry", entry, 0x100200)

# Registers: struct kvm_regs and kvm_sregs.
regs = [int(x) for x in re.findall(r"^reg (\d+)", out, re.M)]
sregs = struct.pack("<39Q", *(int(x) for x in re.findall(r"^sreg (\d+)", out, re.M)))
want("rip, rflags", regs[16:], [entry, 2])
gdt_base, gdt_limit = u("QH", 24 * 8, sregs)
def segment(at): return dict(zip("base limit selector type present dpl db s l g avl unusable".split(), u("QIH9B", at, sregs)))
for i, name in enumerate(["cs", "ds", "es", "fs", "gs", "ss", "tr"]):
    s = segment(i * 24); d = u("Q", gdt_base + s["selector"])[0]
    assert s["selector"] + 7 <= gdt_limit
    # What a processor would load from the descriptor table for this selector.
    bit = lambda n, w=1: d >> n & (1 << w) - 1
    limit = bit(0, 16) | bit(48, 4) << 16
    want(name, s, dict(base=bit(16, 24) | bit(56, 8) << 24, limit=limit << 12 | 0xfff if bit(55) else limit, selector=s["selector"],
        type=bit(40, 4), present=bit(47), dpl=bit(45, 2), db=bit(54), s=bit(44), l=bit(53), g=bit(55), avl=bit(52), unusable=0))
cr0, _, cr3, cr4, _, efer = u("6Q", 28 * 8, sregs)
memory_map = [(0, 0x9fc00, 1), (0x9fc00, 0xe0000 - 0x9fc00, 2), (0xeec00000, 256 << 20, 2),
              (0x100000, 0xc0000000 - 0x100000, 1), (1 << 32, RAM_SIZE - 0xc0000000, 1)]
def string(at): return low[at:low.index(b"\0", at)]
if pvh:
    want("cr0, cr4, efer", (cr0, cr4, efer), (0x11, 0, 0)); want("code", (segment(0)["l"], segment(0)["db"]), (0, 1))
    info = regs[1]
    magic, version, flags, modules, modlist, cmdline, rsdp, memmap, entries, _ = u("IIIIQQQQII", info)
    want("PVH info", (magic, version, flags, modules, string(cmdline)), (0x336ec578, 1, 0, 1, LINE))
    want("PVH initrd", u("QQQQ", modlist), (*INITRD, 0, 0))
    want("PVH memory map", [u("QQI", memmap + 24 * i) for i in range(entries)], memory_map)
else:
    want("paging", (cr0 & 0x80000001, cr4, efer), (0x80000001, 0x20, 0x500)); want("code", (segment(0)["l"], segment(0)["db"]), (1, 0))
    def walk(v):
        table = cr3
        for shift in (39, 30, 21):
            e = u("Q", table + 8 * (v >> shift & 511))[0]
            if not e & 1: return None
            if e & 0x80: return (e & ~0xfff & (1 << 52) - 1) + (v & (1 << shift) - 1)
            table = e & ~0xfff
    for v in [0, 0x1000, entry, regs[6], 0x3fffffff]: want("page walk", walk(v), v)
    want("page walk", walk(1 << 30), None)
    zero = regs[4]
    want("zero page", (u("H", zero + 0x1fe)[0], low[zero + 0x202:zero + 0x206], u8(zero + 0x210)), (0xaa55, b"HdrS", 0xff))
    want("initrd", u("II", zero + 0x218), INITRD); want("command line", string(u("I", zero + 0x228)[0]), LINE)
    want("RSDP", u("Q", zero + 0x70)[0], 0xe0000); assert u("I", zero + 0x238)[0] > len(LINE) and u("I", zero + 0x230)[0]
    want("E820", [u("QQI", zero + 0x2d0 + 20 * i) for i in range(u8(zero + 0x1e8))], memory_map)

# The MP table, found as Linux finds it: on 16 bytes in the last KiB below 640 KiB.
mp = next(a for a in range(639 * 1024, 640 * 1024, 16) if low[a:a + 4] == b"_MP_" and sum(low[a:a + 16]) & 255 == 0)
table = u("I", mp + 4)[0]; size, count = u("H", table + 4)[0], u("H", table + 34)[0]
want("MP checksum", (low[table:table + 4], sum(low[table:table + size]) & 255), (b"PCMP", 0))
at, seen = table + 44, []
while at < table + size:
    seen.append(low[at:at + (20 if u8(at) == 0 else 8)]); at += len(seen[-1])
want("MP entries", (at, len(seen)), (table + size, count))
want("MP processors", [(e[1], e[3]) for e in seen if e[0] == 0], [(0, 3), (1, 1), (2, 1), (3, 1)])
ioapic = [e for e in seen if e[0] == 2]; want("MP I/O APIC", [(e[1], e[3], u("I", 4, e)[0]) for e in ioapic], [(CPUS + 1, 1, 0xfec00000)])
want("MP lines", [e[4:] for e in seen if e[0] == 3], [bytes([0, i, CPUS + 1, i]) for i in range(24)])
want("MP local lines", [(e[1], e[6], e[7]) for e in seen if e[0] == 4], [(3, 0, 0), (1, 255, 1)])

# ACPI, from the root. Linux scans 0xe0000 to 0xfffff in steps of 16.
rsdp = next(a for a in range(0xe0000, 0x100000, 16) if low[a:a + 8] == b"RSD PTR ")
want("RSDP checksums", (sum(low[rsdp:rsdp + 20]) & 255, sum(low[rsdp:rsdp + 36]) & 255, u8(rsdp + 15), u("I", rsdp + 20)[0]), (0, 0, 2, 36))
def sdt(a, signature):
    n = u("I", a + 4)[0]
    want(signature, (low[a:a + 4], sum(low[a:a + n]) & 255, low[a + 10:a + 16]), (signature, 0, b"FIRECK"))
    assert table + size <= a and a + n <= 0xd0000
    return low[a:a + n]
xsdt = sdt(u("Q", rsdp + 24)[0], b"XSDT"); tables = [x[0] for x in struct.iter_unpack("<Q", xsdt[36:])]
fadt, madt, mcfg = sdt(tables[0], b"FACP"), sdt(tables[1], b"APIC"), sdt(tables[2], b"MCFG")
want("FADT", (len(fadt), fadt[8], fadt[131], u("I", 112, fadt)[0], u("H", 109, fadt)[0], fadt[268:]), (276, 6, 5, 1 << 20 | 1 << 5 | 1 << 4, 4, b"FIRECKVM"))
want("MADT", (u("I", 36, madt)[0], madt[44:56]), (0xfee00000, struct.pack("<BBBBII", 1, 12, 0, 0, 0xfec00000, 0)))
want("MADT processors", madt[56:], b"".join(struct.pack("<BBBBI", 0, 8, i, i, 1) for i in range(CPUS)))
want("MCFG", mcfg[36:], struct.pack("<QQHBBI", 0, 0xeec00000, 0, 0, 0, 0))
aml = sdt(u("Q", 140, fadt)[0], b"DSDT")[36:]

# A strict AML reader for the few opcodes in use. It must consume every byte.
def length(p):
    extra = aml[p] >> 6
    n = aml[p] & (0x3f if not extra else 0xf)
    for i in range(extra): n |= aml[p + 1 + i] << 4 + 8 * i
    return p + n, p + 1 + extra
def path(p):
    root = "\\" if aml[p] == 0x5c else ""; p += len(root)
    n, p = (2, p + 1) if aml[p] == 0x2e else (1, p)
    parts = [aml[p + 4 * i:p + 4 * i + 4].decode() for i in range(n)]
    assert all(re.fullmatch("[A-Z_][A-Z0-9_]{3}", x) for x in parts), parts
    return root + ".".join(parts), p + 4 * n
def resources(d):
    found = []
    while d[0] != 0x79:
        if d[0] & 0x80: n = 3 + u("H", 1, d)[0]
        else: n = 1 + (d[0] & 7)
        r, d = d[:n], d[n:]
        if r[0] == 0x86: assert n == 12 and r[3] == 1; found.append(("mem", *u("II", 4, r)))
        elif r[0] == 0x89: assert n == 9 and r[3:5] == b"\x03\x01"; found.append(("irq", u("I", 5, r)[0]))
        elif r[0] == 0x47: lo, hi, align, size = u("HHBB", 2, r); assert lo == hi and align == 1; found.append(("io", lo, size))
        elif r[0] == 0x8a: assert n == 46 and r[3:6] == b"\x00\x0c\x02"; g, lo, hi, t, size = u("5Q", 6, r); assert g == t == 0 and hi == lo + size - 1; found.append(("qmem", lo, size))
        else: sys.exit(f"FAIL resource {r[0]:#x}")
    assert len(d) == 2
    return found
def value(p):
    op = aml[p]
    if op == 1: return 1, p + 1
    if op == 0x0a: return aml[p + 1], p + 2
    if op == 0x0b: return u("H", p + 1, aml)[0], p + 3
    if op == 0x0c: return u("I", p + 1, aml)[0], p + 5
    if op == 0x0d: e = aml.index(b"\0", p); return aml[p + 1:e].decode(), e + 1
    if op == 0x68: return "Arg0", p + 1
    if op == 0x11: stop, p = length(p + 1); n, p = value(p); assert p + n == stop; return resources(aml[p:stop]), stop
    if op == 0x12:
        stop, p = length(p + 1); n, p, got = aml[p], p + 1, []
        while p < stop: x, p = value(p); got.append(x)
        assert p == stop and len(got) == n
        return got, p
    sys.exit(f"FAIL opcode {op:#x} at {p:#x}")
def terms(p, stop):
    found = {}
    while p < stop:
        if aml[p:p + 2] == b"\x5b\x82": inner, q = length(p + 2); name, q = path(q); assert inner <= stop; found[name] = terms(q, inner); p = inner
        elif aml[p] == 0x08: name, p = path(p + 1); found[name], p = value(p)
        elif aml[p] == 0x14: inner, q = length(p + 1); name, q = path(q); found[name] = (aml[q], terms(q + 1, inner)); p = inner
        elif aml[p] == 0xa4: found["return"], p = value(p + 1)
        elif aml[p] == 0xa0:
            inner, q = length(p + 1); assert aml[q] == 0x93
            a, q = value(q + 1); b, q = value(q); found[f"{a} == {b}"] = terms(q, inner); p = inner
        elif aml[p] == 0x86: name, p = path(p + 1); found["notify"], p = (name, value(p)[0]), value(p)[1]
        else: sys.exit(f"FAIL opcode {aml[p]:#x} at {p:#x}")
    assert p == stop
    return found
def eisa(text):
    a, b, c = (ord(x) - 64 for x in text[:3]); n = int(text[3:], 16)
    return struct.unpack("<I", struct.pack(">HH", a << 10 | b << 5 | c, n))[0]
devices = {f"V{i:03}": {"_HID": "LNRO0005", "_UID": i, "_CCA": 1, "_CRS": [("mem", at, 0x1000), ("irq", line)]} for i, (at, line) in enumerate(VIRTIO)}
devices |= {
    "_SB_.VGEN": {"_HID": "VMGENCTR", "_CID": "VM_Gen_Counter", "_DDN": "VM_Gen_Counter", "ADDR": [0xdfff0, 0]},
    "_SB_.VCLK": {"_HID": "AMZNC10C", "_CID": "VMCLOCK", "_DDN": "VMCLOCK", "_STA": (0, {"return": 15}), "_CRS": [("qmem", 0xde000, 0x1000)]},
    "_SB_.GED_": {"_HID": "ACPI0013", "_CRS": [("irq", 8), ("irq", 9)],
                  "_EVT": (9, {"Arg0 == 8": {"notify": ("\\_SB_.VGEN", 0x80)}, "Arg0 == 9": {"notify": ("\\_SB_.VCLK", 0x80)}})},
    "_SB_.COM1": {"_HID": eisa("PNP0501"), "_UID": 0, "_DDN": "COM1", "_CRS": [("irq", 4), ("io", 0x3f8, 8)]},
    "_SB_.PS2_": {"_HID": eisa("PNP0303"), "_STA": (0, {"return": 15}), "_CRS": [("io", 0x60, 1), ("io", 0x64, 1), ("irq", 1)]},
}
got = terms(0, len(aml)); want("DSDT devices", list(got), list(devices)); want("DSDT", got, devices)
print(f"PASS: {'PVH' if pvh else 'Linux 64-bit'} boot of {sys.argv[1].rsplit('/', 1)[-1]}: kernel, registers, memory map, MP table, ACPI")
