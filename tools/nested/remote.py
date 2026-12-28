"""Runs the nested host's init on another Linux machine, in a chroot of its own.

Usage: remote.py HOST_COMMAND SECONDS DEST=SRC..., with DEST=SRC as mkcpio.py
takes them. HOST_COMMAND is what LINUX_HOST says, such as "ssh root@machine".
The machine keeps the files in ~/.cache/bloodvm, so each is sent only once.
"""
import gzip
import hashlib
import io
import os
import shlex
import subprocess
import sys
import tarfile

host, limit, places = shlex.split(sys.argv[1]), int(sys.argv[2]), [p.split("=", 1) for p in sys.argv[3:]]
ssh = lambda script, **more: subprocess.run([*host, script], **more)

files, build = {}, []
for dest, src in places:
    at = shlex.quote(dest)
    if src == "@dir":
        build.append(f"mkdir -p {at}")
    elif not src.startswith("@node"):  # init mounts a devtmpfs, which has the nodes
        with open(src, "rb") as f:
            body = f.read()
        name = hashlib.sha256(body).hexdigest()
        files[name] = body
        build.append(f"cp $cache/{name} {at}")

listing = ssh("mkdir -p ~/.cache/bloodvm && ls ~/.cache/bloodvm", stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, check=True)
there = set(listing.stdout.decode().split())
packed = io.BytesIO()
with tarfile.open(fileobj=packed, mode="w") as tar:
    for name in files.keys() - there:
        info = tarfile.TarInfo(name)
        info.size, info.mode = len(files[name]), 0o755
        tar.addfile(info, io.BytesIO(files[name]))

# Everything mounted or started there is gone when this ends.
script = f"""
root=; [ "$(id -u)" = 0 ] || root=sudo
for m in tun loop; do $root modprobe $m 2> /dev/null; done
cache=~/.cache/bloodvm; new=$(mktemp -d) && dir=$(mktemp -d) || exit
cd $new && gunzip | tar xf - && {{ [ -z "$(ls)" ] || mv * $cache/; }} && rmdir $new && cd $dir || exit
{" && ".join(build)} || exit
# Without this, a run that takes too long would leave its programs behind.
kill=; unshare --help 2>&1 | grep -q kill-child && kill=--kill-child
$root timeout {limit} unshare -m -p -n -f $kill chroot $dir /bin/busybox env IN_CHROOT=1 /bin/busybox sh /init < /dev/null 2>&1
cd / && $root rm -rf $dir
"""
sys.stdout.flush()
ran = ssh(script, input=gzip.compress(packed.getvalue(), 6), stdout=subprocess.PIPE)
sys.stdout.buffer.write(ran.stdout.replace(b"\r", b""))
