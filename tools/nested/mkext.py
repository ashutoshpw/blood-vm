"""Writes an empty ext4 file system without a journal: mkext.py IMAGE MIB. macOS has no tool for it."""
import struct, sys

BLOCK, GROUP, INODES, INODE = 4096, 32768, 1024, 256
TABLE = INODES * INODE // BLOCK
USED = 4 + TABLE  # Each group: super block, descriptors, two bitmaps, inodes.
groups = int(sys.argv[2]) * 256 // GROUP
bitmap = lambda used, size: ((1 << used) - 1 | ((1 << BLOCK * 8) - (1 << size))).to_bytes(BLOCK, "little")

table = b""
for g in range(groups):
    at, root = g * GROUP, g == 0  # The first group holds the root directory, inode 2, and reserved inodes.
    table += struct.pack("<IIIHHH14x", at + 2, at + 3, at + 4, GROUP - USED - root, INODES - 10 * root, int(root))
head = struct.pack(
    "<13I6H4I2HI2H3I", INODES * groups, GROUP * groups, 0, (GROUP - USED) * groups - 1, INODES * groups - 10, 0, 2, 2,
    GROUP, GROUP, INODES, 0, 0, 0, 65535, 0xEF53, 1, 1, 0, 0, 0, 0, 1, 0, 0, 11, INODE, 0, 0, 0x42, 2)  # File types, extents; large files.
head = head.ljust(BLOCK - 1024, b"\0")
with open(sys.argv[1], "wb") as f:
    f.truncate(groups * GROUP * BLOCK)
    for g in range(groups):
        f.seek(g * GROUP * BLOCK)
        f.write(b"\0" * 1024 + head if g == 0 else head.ljust(BLOCK, b"\0"))
        f.write(table.ljust(BLOCK, b"\0") + bitmap(USED + (g == 0), GROUP) + bitmap(10 * (g == 0), INODES))
    f.seek(4 * BLOCK + INODE)
    f.write(struct.pack("<HHIIIIIHHII4xI", 0o40755, 0, BLOCK, 0, 0, 0, 0, 0, 2, 8, 0, USED))
    f.seek(USED * BLOCK)
    f.write(struct.pack("<IHBB4s", 2, 12, 1, 2, b".") + struct.pack("<IHBB4s", 2, BLOCK - 12, 2, 2, b".."))
