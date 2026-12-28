"""Writes a kernel that prints one byte on the serial port and stops.
Usage: tiny_kernel.py FILE aarch64|x86_64 [BYTES|forever|idle-net]; BYTES makes the
file that large, `forever` keeps printing, `idle-net` (x86-64) starts a network
device without queues instead, as in tests/guest/bare.py.

tests/launch.c times how long a monitor takes to get that far.
"""
import os
import struct
import sys

path, arch = sys.argv[1:3]
forever = sys.argv[3:] == ["forever"]
size = 4096 if forever or sys.argv[3:] in ([], ["idle-net"]) else int(sys.argv[3])
if arch == "aarch64":
    code = struct.pack("<5I",
        0xD2A80001,  # mov x1, #0x40000000
        0x91400821,  # add x1, x1, #2, lsl #12     (the UART at 0x40002000)
        0x52800020,  # mov w0, #1
        0x39000020,  # strb w0, [x1]
        0x17FFFFFF if forever else 0x14000000)  # b .  or, to print forever, b .-4
    # Documentation/arch/arm64/booting.rst: branch over the header, text offset,
    # image size, flags, three reserved words, magic, PE offset.
    header = struct.pack("<2I6Q4sI", 0x14000010, 0, 0, 4096, 0xA, 0, 0, 0, b"ARM\x64", 0)
    image = header + code
else:
    code = bytes([0x66, 0xBA, 0xF8, 0x03,  # mov dx, 0x3f8
                  0xB0, 0x01,              # mov al, 1
                  0xEE,                    # out dx, al
                  0xEB, 0xFD if forever else 0xFE])  # jmp .-1  or  jmp .
    if sys.argv[3:] == ["idle-net"]:
        store = lambda at, value: bytes([0xC7, 0x47, at]) + struct.pack("<I", value)  # mov dword [rdi + at], value
        code = (bytes.fromhex("c7042518a00000830000c0")  # map the GiB at 0xc0000000 in the monitor's page table
            + bytes.fromhex("bf001000c0")  # mov edi, 0xc0001000
            + store(0x70, 3) + store(0x24, 1) + store(0x20, 1) + store(0x70, 11) + store(0x70, 15)
            + bytes([0xF4, 0xEB, 0xFD]))  # hlt, again
    # A 64-bit ELF file whose one segment, the whole file, loads at 16 MiB.
    start = 16 << 20
    head = struct.pack("<16sHHIQQQIHHHHHH", b"\x7fELF\x02\x01\x01", 2, 62, 1, start + 120, 64, 0, 0, 64, 56, 1, 0, 0, 0)
    segment = struct.pack("<IIQQQQQQ", 1, 5, 0, start, start, size, size, 4096)
    image = head + segment + code
image = image.ljust(4096, b"\0")
open(path, "wb").write(image + os.urandom(size - len(image)))
