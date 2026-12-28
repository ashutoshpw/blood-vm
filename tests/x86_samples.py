#!/usr/bin/env python3
"""Writes a PVH ELF file and a bzImage, just real enough to load, into a directory."""
import os, struct, sys

note = struct.pack("<III4s4s", 4, 4, 6, b"Xen\0", b"abcd") + struct.pack("<III4sI", 4, 4, 18, b"Xen\0", 0x1000040)
def phdr(kind, offset, paddr, filesz, memsz): return struct.pack("<IIQQQQQQ", kind, 5, offset, paddr, paddr, filesz, memsz, 4096)
elf = b"\x7fELF\2\1\1".ljust(16, b"\0") + struct.pack("<HHIQQQIHHHHHH", 2, 62, 1, 0x1000000, 64, 0, 0, 64, 56, 3, 0, 0, 0)
# The first segment is aligned like the file, the second isn't, and both have zeroed data after them.
elf += phdr(1, 0x1000, 0x1000000, 0x2345, 0x4000) + phdr(1, 0x3400, 0x1010010, 0x1801, 0x3000) + phdr(4, 0x200, 0, len(note), len(note))
elf = elf.ljust(0x200, b"\0") + note
elf = elf.ljust(0x1000, b"\0") + bytes(i * 7 + (i >> 8) & 255 for i in range(0x4000))
open(os.path.join(sys.argv[1], "pvh"), "wb").write(elf)

image = bytearray(i * 5 + (i >> 8) & 255 for i in range(5 * 512 + 0x5123))
image[0x1f1:0x270] = bytes(0x270 - 0x1f1)
struct.pack_into("<BHIHHHH4sH", image, 0x1f1, 4, 0, 0, 0, 0, 0, 0xaa55, b"\xeb\x6aHd"[:4], 0)
image[0x202:0x206] = b"HdrS"
struct.pack_into("<H", image, 0x206, 0x20f); image[0x211] = 1
struct.pack_into("<I", image, 0x214, 0x100000); struct.pack_into("<H", image, 0x236, 1)
struct.pack_into("<I", image, 0x230, 0x200000); struct.pack_into("<QII", image, 0x258, 0x1000000, 0x800000, 0)
open(os.path.join(sys.argv[1], "bzimage"), "wb").write(image)
