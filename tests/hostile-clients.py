"""Misbehaves on the API socket SOCKET of the monitor with process id PID.

Usage: hostile-clients.py SOCKET PID, before the microVM starts.

The monitor must refuse what is wrong and keep serving everyone else.
"""
import random
import socket
import subprocess
import sys
import time

INFO = b"GET / HTTP/1.1\r\n\r\n"


def client():
    deadline = time.monotonic() + 5
    while True:
        s = socket.socket(socket.AF_UNIX)
        s.settimeout(5)
        try:
            s.connect(sys.argv[1])
            return s
        except ConnectionRefusedError:
            # macOS refuses while the queue is full, where Linux waits.
            s.close()
            if time.monotonic() > deadline:
                raise
            time.sleep(0.01)


def everything(s):
    out = b""
    try:
        while data := s.recv(65536):
            out += data
    except (TimeoutError, ConnectionError):
        pass
    return out


def answers():
    with client() as s:
        s.sendall(INFO)
        return s.recv(4096).startswith(b"HTTP/1.1 200")


def push(s, data):
    """Sends what the monitor takes; it may hang up first."""
    try:
        s.sendall(data)
    except ConnectionRefusedError:
        raise
    except OSError:
        return False
    return True


def cpu_time():
    minutes, seconds = subprocess.check_output(["ps", "-o", "time=", "-p", sys.argv[2]], text=True).split(":")
    return int(minutes) * 60 + float(seconds)


def check(name, good):
    print("ok" if good else "not ok", name)
    failed.append(name) if not good else None


failed = []
with client() as s:
    for b in INFO:
        s.sendall(bytes([b]))
        time.sleep(0.005)
    check("byte-by-byte", s.recv(4096).startswith(b"HTTP/1.1 200"))
with client() as s:
    s.sendall(INFO * 20)
    time.sleep(0.5)
    check("pipelined", s.recv(65536).count(b"HTTP/1.1 200") == 20)
with client() as s:
    s.sendall(b"PUT /drives/x HTTP/1.1\r\nContent-Length: 40000\r\n\r\n" + b"x" * 100)
    check("unfinished-body", answers())
with client() as s:
    cut = not all(push(s, b"A" * 65536) for _ in range(64))
    check("endless-line", cut and answers())
with client() as s:
    s.setblocking(False)
    sent = 0
    try:
        for _ in range(100000):
            sent += s.send(INFO)
    except BlockingIOError:
        pass
    check("never-reads", answers() and sent < 1 << 20)
    before = cpu_time()
    time.sleep(1)
    check("waits-quietly", cpu_time() - before < 0.1)
rounds = 0
for _ in range(20):
    crowd = [client() for _ in range(10)]
    crowd[9].sendall(INFO)
    rounds += crowd[9].recv(4096).startswith(b"HTTP/1.1 200")
    for s in crowd:
        s.close()
check("room-after-hanging-up", rounds == 20)
for _ in range(300):
    with client() as s:
        push(s, INFO[: random.randrange(len(INFO) + 1)])
time.sleep(0.2)
check("hangs-up", answers())
crowd = [client() for _ in range(10)]
with client() as s:
    check("eleventh-client", everything(s).startswith(b"HTTP/1.1 503"))
crowd[9].sendall(INFO)
check("tenth-client", crowd[9].recv(4096).startswith(b"HTTP/1.1 200"))
for s in crowd:
    s.close()
time.sleep(0.2)
random.seed(1)
for _ in range(500):
    with client() as s:
        push(s, random.randbytes(random.randrange(1, 3000)) + b"\r\n\r\n")
time.sleep(0.2)
check("noise", answers())
sys.exit(bool(failed))
