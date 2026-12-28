"""Runs a command whose output goes to a pipe that is full and never read.

Usage: stalled-reader.py SECONDS ERRORS COMMAND...
Exits as the command did, or with 124 if it didn't end in time.
"""
import os
import subprocess
import sys

seconds, errors, command = float(sys.argv[1]), sys.argv[2], sys.argv[3:]
reader, writer = os.pipe()
os.set_blocking(writer, False)
for size in (4096, 1):
    try:
        while True:
            os.write(writer, bytes(size))
    except BlockingIOError:
        pass
os.set_blocking(writer, True)
with open(errors, "wb") as err:
    child = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=writer, stderr=err)
try:
    sys.exit(child.wait(seconds))
except subprocess.TimeoutExpired:
    child.kill()
    child.wait()
    sys.exit(124)
