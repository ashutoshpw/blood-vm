#!/usr/bin/env python3
"""Runs real programs in a guest and compares two monitors: Ubuntu with a Python
and a Node.js web service, started cold, restored from a snapshot, and snapshotted
while requests arrive. Every answer is checked against a known one.

Usage, as root on Linux: run.py KERNEL IMAGE RUNS MONITOR...
"""
import json, os, socket, statistics, subprocess, sys, tempfile, threading, time

KERNEL, IMAGE, RUNS, MONITORS = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4:]
TAP, HOST, GUEST, MAC = "bvm0", "172.31.9.1", "172.31.9.2", "06:00:ac:1f:09:02"
PORTS = {"python": 8001, "node": 8002}
known = {}  # (service, seed) -> answer

def sh(*command, **more): return subprocess.run(command, check=True, **more)

class Monitor:
    def __init__(self, program, dir):
        self.path = os.path.join(dir, "api")
        if os.path.exists(self.path): os.unlink(self.path)
        self.process = subprocess.Popen([program, "--api-sock", self.path], stdin=subprocess.DEVNULL, stdout=open(os.path.join(dir, "log"), "wb"), stderr=subprocess.STDOUT)
        self.api = socket.socket(socket.AF_UNIX)
        while True:
            try: self.api.connect(self.path); break
            except OSError: time.sleep(0.0005)
    def ask(self, method, path, body):
        text = json.dumps(body)
        self.api.sendall(f"{method} {path} HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: {len(text)}\r\n\r\n{text}".encode())
        answer = self.api.recv(65536).decode()
        if " 204" not in answer.split("\r\n")[0]: raise SystemExit(f"{method} {path}: {answer}")
    def end(self):
        self.process.kill(); self.process.wait(); self.api.close()

def request(service, seed, wait=1.0):
    """One request on a connection of its own. Returns the answer, or None if nobody listens."""
    try:
        with socket.create_connection((GUEST, PORTS[service]), timeout=wait) as s:
            s.settimeout(20)
            s.sendall(f"GET /{seed} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n".encode())
            data = b""
            while part := s.recv(65536): data += part
    except (ConnectionError, socket.timeout, OSError): return None
    return data.split(b"\r\n\r\n", 1)[-1].decode()

def check(service, seed, answer):
    if known.setdefault((service, seed), answer) != answer or not answer or len(answer) != 64: raise SystemExit(f"wrong answer from {service} for {seed}: {answer!r}")

def boot(program, dir):
    vm = Monitor(program, dir)
    vm.ask("PUT", "/machine-config", {"vcpu_count": 2, "mem_size_mib": 512, "track_dirty_pages": True})
    vm.ask("PUT", "/boot-source", {"kernel_image_path": KERNEL, "boot_args": f"console=ttyS0 quiet reboot=k panic=1 init=/sbin/workload ip={GUEST}::{HOST}:255.255.255.0::eth0:off"})
    vm.ask("PUT", "/drives/root", {"drive_id": "root", "path_on_host": IMAGE, "is_root_device": True, "is_read_only": True})
    vm.ask("PUT", "/network-interfaces/eth0", {"iface_id": "eth0", "host_dev_name": TAP, "guest_mac": MAC})
    start = time.perf_counter()
    vm.ask("PUT", "/actions", {"action_type": "InstanceStart"})
    took = {}
    while len(took) < 2:
        for service in PORTS:
            if service not in took and (answer := request(service, 7, 0.1)):
                check(service, 7, answer); took[service] = time.perf_counter() - start
        time.sleep(0.005)
        if time.perf_counter() - start > 90: raise SystemExit("the services never answered: " + open(os.path.join(dir, "log")).read()[-2000:])
    return vm, took

def snapshot(vm, dir, ahead):
    memory = os.path.join(dir, "memory")
    if ahead: vm.ask("PUT", "/snapshot/prepare", {"mem_file_path": memory})
    vm.ask("PATCH", "/vm", {"state": "Paused"})
    vm.ask("PUT", "/snapshot/create", {"snapshot_type": "Diff" if ahead else "Full", "snapshot_path": os.path.join(dir, "state"), "mem_file_path": memory})
    vm.ask("PATCH", "/vm", {"state": "Resumed"})

def longest_answer(vm, dir, ahead):
    """The longest a client waited while the VM was snapshotted. A connection stays open."""
    s = socket.create_connection((GUEST, PORTS["python"]), timeout=20)
    waits, stop = [], threading.Event()
    def client():
        while not stop.is_set():
            start = time.perf_counter()
            s.sendall(b"GET /7 HTTP/1.1\r\nHost: x\r\n\r\n")
            data = b""
            while data.count(b"\r\n\r\n") == 0 or len(data.split(b"\r\n\r\n", 1)[1]) < 64: data += s.recv(65536)
            check("python", 7, data.split(b"\r\n\r\n", 1)[1].decode())
            waits.append(time.perf_counter() - start)
    t = threading.Thread(target=client); t.start()
    time.sleep(0.3); usual = statistics.median(waits); before = len(waits)
    if os.path.exists(os.path.join(dir, "memory")): os.unlink(os.path.join(dir, "memory"))
    snapshot(vm, dir, ahead)
    time.sleep(0.2); stop.set(); t.join(); s.close()
    return usual, max(waits[before:])

def show(what, name, values):
    values = sorted(v * 1000 for v in values)
    print(f"{what} | {name} | median {statistics.median(values):.1f} ms ({values[0]:.1f} to {values[-1]:.1f}), {len(values)} runs", flush=True)

def main():
    sh("ip", "tuntap", "add", TAP, "mode", "tap")
    try:
        sh("ip", "addr", "add", f"{HOST}/24", "dev", TAP); sh("ip", "link", "set", TAP, "up")
        sh("ip", "neigh", "replace", GUEST, "lladdr", MAC, "dev", TAP, "nud", "permanent")
        with tempfile.TemporaryDirectory(dir=os.environ.get("DIR", "/dev/shm")) as top:
            compare(top)
    finally: sh("ip", "link", "del", TAP)
    print("all answers right")
    print("PASS")

def compare(top):
    names, dirs = [os.path.basename(m) for m in MONITORS], []
    ours = [ "bloodvm" in n for n in names ]
    for program, name, mine in zip(MONITORS, names, ours):
        dir = os.path.join(top, str(len(dirs))); os.mkdir(dir); dirs.append(dir)
        cold = {s: [] for s in PORTS}
        for i in range(3):
            vm, took = boot(program, dir)
            for s in PORTS: cold[s].append(took[s])
            if i < 2: vm.end()
        for s in PORTS: show(f"cold start until {s} answers", name, cold[s])
        for seed in range(1, 60):
            for s in PORTS: check(s, seed, request(s, seed))
        for ahead in ([False, True] if mine else [False]):
            found = [longest_answer(vm, dir, ahead) for _ in range(RUNS)]
            show("usual answer", name, [f[0] for f in found])
            show("longest answer during a snapshot" + (", copied ahead" if ahead else ""), name, [f[1] for f in found])
        os.unlink(os.path.join(dir, "memory")); snapshot(vm, dir, mine)
        vm.end()
        print(f"snapshot size | {name} | {os.stat(os.path.join(dir, 'memory')).st_blocks / 2048:.0f} MiB", flush=True)
    # BloodVM also without huge pages for the memory that was free.
    ways = [(m, {}) for m in range(len(MONITORS))] + [(m, {"huge_pages": "None"}) for m in range(len(MONITORS)) if ours[m]]
    warm = {(w, s): [] for w in range(len(ways)) for s in PORTS}
    for i in range(RUNS):
        for k in range(len(ways)):
            w = (i + k) % len(ways)  # None always goes first.
            m, more = ways[w]
            for s in PORTS:
                vm = Monitor(MONITORS[m], dirs[m])
                time.sleep(0.01)
                start = time.perf_counter()
                vm.ask("PUT", "/snapshot/load", {"snapshot_path": f"{dirs[m]}/state", "mem_backend": {"backend_path": f"{dirs[m]}/memory", "backend_type": "File"}, "resume_vm": True, **more})
                answer = request(s, 100 + i, 5)
                warm[w, s].append(time.perf_counter() - start)
                check(s, 100 + i, answer)
                for other in PORTS: check(other, 7, request(other, 7))
                vm.end()
    for s in PORTS:
        for w, (m, more) in enumerate(ways): show(f"restore until {s} answers" + (", small pages" if more else ""), names[m], warm[w, s])

main()
