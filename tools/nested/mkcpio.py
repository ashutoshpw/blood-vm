"""Writes a newc initramfs: mkcpio.py OUT DEST=SRC[:mode]... (SRC '@dir' makes a directory, '@node:MAJ:MIN' a character device)."""
import os, sys
out = open(sys.argv[1], "wb"); ino = 0
def put(name, mode, body=b"", rdev=(0, 0)):
    global ino; ino += 1
    n = name.encode() + b"\0"
    h = "070701" + "".join("%08X" % v for v in (ino, mode, 0, 0, 1, 0, len(body), 0, 0, *rdev, len(n), 0))
    b = h.encode() + n; b += b"\0" * (-len(b) % 4); b += body; out.write(b + b"\0" * (-len(b) % 4))
for arg in sys.argv[2:]:
    dest, src = arg.split("=", 1)
    if src == "@dir": put(dest, 0o40755)
    elif src.startswith("@node"): _, a, b = src.split(":"); put(dest, 0o20666, rdev=(int(a), int(b)))
    else: put(dest, 0o100755, open(src, "rb").read())
put("TRAILER!!!", 0); out.write(b"\0" * (-out.tell() % 512))
