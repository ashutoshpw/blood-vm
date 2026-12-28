"""Writes a tiny arm64 Linux program to the file named by the first argument.

It stores the byte 123 at 0x40000000, Firecracker's boot timer, through
/dev/mem. The guest's busybox has no tool that maps memory.
"""
import struct
import sys

CODE = [
    0x92800C60,  # mov  x0, #-100          openat(AT_FDCWD, "/dev/mem", O_RDWR | O_SYNC)
    0x10000241,  # adr  x1, path
    0xD2820042,  # mov  x2, #0x1002
    0xF2A00202,  # movk x2, #0x10, lsl #16
    0xD2800708,  # mov  x8, #56
    0xD4000001,  # svc  #0
    0xAA0003E4,  # mov  x4, x0             mmap(0, 4096, READ | WRITE, SHARED, fd, 0x40000000)
    0xD2800000,  # mov  x0, #0
    0xD2820001,  # mov  x1, #4096
    0xD2800062,  # mov  x2, #3
    0xD2800023,  # mov  x3, #1
    0xD2A80005,  # mov  x5, #0x40000000
    0xD2801BC8,  # mov  x8, #222
    0xD4000001,  # svc  #0
    0x52800F61,  # mov  w1, #123
    0x39000001,  # strb w1, [x0]
    0xD2800000,  # mov  x0, #0             exit(0)
    0xD2800BA8,  # mov  x8, #93
    0xD4000001,  # svc  #0
]
code = struct.pack(f"<{len(CODE)}I", *CODE) + b"/dev/mem\0"
base, head = 0x400000, 64 + 56
size = head + len(code)
elf = b"\x7fELF\x02\x01\x01".ljust(16, b"\0")
elf += struct.pack("<HHIQQQIHHHHHH", 2, 183, 1, base + head, 64, 0, 0, 64, 56, 1, 0, 0, 0)
elf += struct.pack("<IIQQQQQQ", 1, 5, 0, base, base, size, size, 0x1000)
with open(sys.argv[1], "wb") as out:
    out.write(elf + code)
