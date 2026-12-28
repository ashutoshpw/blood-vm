"""Writes an arm64 kernel Image that does something Linux never does.

Usage: bare.py again|top|idle-net FILE
"""
import struct
import sys

# Turns vCPU 1 on twice, prints 1 if the second call says ALREADY_ON (-4) and 0
# if not, and powers off two seconds later.
AGAIN = [
    0xD2A80014,  #     mov  x20, #0x40000000
    0x91400A94,  #     add  x20, x20, #2, lsl #12   the UART
    0x100003C5,  #     adr  x5, flag
    0x94000012,  #     bl   on
    0xF94000A6,  # 1:  ldr  x6, [x5]
    0xB4FFFFE6,  #     cbz  x6, 1b
    0x9400000F,  #     bl   on
    0xB100101F,  #     cmn  x0, #4
    0x1A9F17F5,  #     cset w21, eq
    0x1100C2B5,  #     add  w21, w21, #'0'
    0x39000295,  #     strb w21, [x20]
    0xD53BE007,  #     mrs  x7, cntfrq_el0
    0xD37FF8E7,  #     lsl  x7, x7, #1
    0xD53BE048,  #     mrs  x8, cntvct_el0
    0x8B0800E7,  #     add  x7, x7, x8
    0xD53BE048,  # 2:  mrs  x8, cntvct_el0
    0xEB07011F,  #     cmp  x8, x7
    0x54FFFFCB,  #     b.lt 2b
    0xD2B08000,  #     mov  x0, #0x84000000
    0x91002000,  #     add  x0, x0, #8              SYSTEM_OFF
    0xD4000002,  #     hvc  #0
    0xD2B88000,  # on: mov  x0, #0xc4000000
    0x91000C00,  #     add  x0, x0, #3              CPU_ON
    0xD2800021,  #     mov  x1, #1
    0x10000062,  #     adr  x2, second
    0xD4000002,  #     hvc  #0
    0xD65F03C0,  #     ret
    0xD2800026,  # second: mov x6, #1
    0x10000085,  #     adr  x5, flag
    0xF90000A6,  #     str  x6, [x5]
    0x14000000,  #     b    .
    0xD503201F,  #     nop
    0, 0,        # flag
]

# Maps a page at the very top of the address space and runs the SMC that ends
# it, so the program counter wraps to 0. Nothing is there, and the handler of
# that fault powers off.
TOP = [
    0xD2B00400,  # mov  x0, #0x80200000   where this image is
    0x91200001,  # add  x1, x0, #0x800
    0xD518C001,  # msr  vbar_el1, x1
    0xD2801FE1,  # mov  x1, #0xff
    0xD518A201,  # msr  mair_el1, x1
    0xD286A321,  # mov  x1, #0x3519       39-bit addresses, 4 KiB pages
    0xF2B6A321,  # movk x1, #0xb519, lsl #16
    0xF2C00041,  # movk x1, #0x2, lsl #32
    0xD5182041,  # msr  tcr_el1, x1
    0x91400401,  # add  x1, x0, #1, lsl #12
    0xD5182001,  # msr  ttbr0_el1, x1
    0x91400801,  # add  x1, x0, #2, lsl #12
    0xD5182021,  # msr  ttbr1_el1, x1
    0xD5033FDF,  # isb
    0xD5381001,  # mrs  x1, sctlr_el1
    0xB2400021,  # orr  x1, x1, #1
    0xD5181001,  # msr  sctlr_el1, x1
    0xD5033FDF,  # isb
    0xD2B08000,  # mov  x0, #0x84000000   PSCI_VERSION
    0x92800069,  # mov  x9, #-4
    0xD61F0120,  # br   x9
]
# Gets the first virtio device, a network interface, going without setting up a
# queue, and sleeps.
IDLE_NET = [
    0xD2A80013,  #     mov  x19, #0x40000000
    0x91401273,  #     add  x19, x19, #4, lsl #12
    0x52800060,  #     mov  w0, #3
    0xB9007260,  #     str  w0, [x19, #0x70]   ACKNOWLEDGE and DRIVER
    0x52800021,  #     mov  w1, #1
    0xB9002661,  #     str  w1, [x19, #0x24]
    0xB9002261,  #     str  w1, [x19, #0x20]   VIRTIO_F_VERSION_1
    0x52800160,  #     mov  w0, #11
    0xB9007260,  #     str  w0, [x19, #0x70]   FEATURES_OK
    0x528001E0,  #     mov  w0, #15
    0xB9007260,  #     str  w0, [x19, #0x70]   DRIVER_OK
    0xD503207F,  # 1:  wfi
    0x17FFFFFF,  #     b    1b
]
OFF = [0xD2B08000, 0x91002000, 0xD4000002]
SMC = 0xD4000003

image = bytearray(0x6000)
# Documentation/arch/arm64/booting.rst, as in tests/tiny_kernel.py.
struct.pack_into("<2I6Q4sI", image, 0, 0x14000010, 0, 0, len(image), 0xA, 0, 0, 0, b"ARM\x64", 0)
code = {"again": AGAIN, "top": TOP, "idle-net": IDLE_NET}[sys.argv[1]]
struct.pack_into(f"<{len(code)}I", image, 0x40, *code)
if sys.argv[1] == "top":
    base = 0x80200000
    struct.pack_into("<3I", image, 0x800 + 0x200, *OFF)
    # The low half maps devices and this image, 1 GiB each.
    struct.pack_into("<3Q", image, 0x1000, 0, 0x40000405, 0x80000701)
    # The high half maps its last page through three levels.
    for table, entry in (0x2000, 0x3003), (0x3000, 0x4003), (0x4000, 0x5703):
        struct.pack_into("<Q", image, table + 511 * 8, base + entry)
    struct.pack_into("<I", image, 0x5FFC, SMC)
with open(sys.argv[2], "wb") as out:
    out.write(image)
