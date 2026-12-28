"""Unpacks an EFI zboot arm64 kernel (vmlinuz) into the raw Image a VMM boots."""
import struct, sys, zlib
src, dst = sys.argv[1:]
data = open(src, "rb").read()
assert data[4:8] == b"zimg" and data[24:28] == b"gzip", "not a gzip zboot kernel"
offset, size = struct.unpack_from("<II", data, 8)
open(dst, "wb").write(zlib.decompress(data[offset:offset + size], 31))
