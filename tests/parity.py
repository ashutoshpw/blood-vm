"""Compares the answers in a transcript of tests/parity.sh.

Usage: parity.py TRANSCRIPT EXPECTED. EXPECTED lists the known differences.
"""
import json
import sys


def load(path):
    answers, logs, vmm, current = {"bloodvm": [], "firecracker": []}, [], "bloodvm", None
    for line in open(path, errors="replace").read().split("\n"):
        name = line.split(" ", 1)[0]
        if name == "===":
            vmm, current = line[4:].strip(), None
        elif name in answers:
            logs.append(line)
            current = None
        elif line.startswith(">>> "):
            current = [line[4:].rstrip(), []]
            answers[vmm].append(current)
        elif current is not None:
            current[1].append(line)
    return answers, logs


def blocks(lines):
    """Splits what differs by request, so that no difference hides behind another request's."""
    out = []
    for line in lines:
        if line.startswith(">>> "):
            out.append([])
        out[-1].append(line)
    return out


def plain(answer):
    # The length follows from the text, which holds the monitor's name.
    text = "\n".join(l for l in answer if not l.startswith("Content-Length: ")).strip()
    return text.replace('"vmm_version":"0.1.0","app_name":"BloodVM"', '"vmm_version":"1.19.0","app_name":"Firecracker"').split("\n")


answers, logs = load(sys.argv[1])
ours, theirs = answers["bloodvm"], answers["firecracker"]
found = []
for (request, a), (other, b) in zip(ours, theirs):
    assert request.replace("/tmp/bloodvm/", "/tmp/firecracker/") == other, (request, other)
    a, b = plain(a), plain(b)
    if a != b:
        differs = lambda x, y: [l for l in x if l not in y]
        found += [f">>> {request[:150]}", *(f"bloodvm     {l[:300]}" for l in differs(a, b)), *(f"firecracker {l[:300]}" for l in differs(b, a))]
expected = blocks(open(sys.argv[2]).read().split("\n")[:-1])
problems = [l for block in blocks(found) if block not in expected for l in block]
print("\n".join(problems))
print(f"{len(ours)} requests, {sum(l.startswith('>>> ') for l in found)} answered differently, {len(problems)} unexpected lines")

status = [l for l in logs if "exit status" in l]
guest = [l for l in logs if " serial| " in l and ("ok " in l)]
print("\n".join(status + guest))
lines = {vmm: [json.loads(l.split("| ", 1)[1]) for l in logs if l.startswith(f"{vmm} metrics| ")] for vmm in answers}
shape = lambda line: {g: list(v) if isinstance(v, dict) else None for g, v in line.items()}
same = lines["bloodvm"] and [shape(l) for l in lines["bloodvm"]] == [shape(l) for l in lines["firecracker"]]
print("metrics lines have", "the same" if same else "DIFFERENT", "groups and fields:", *(len(l) for l in lines.values()), "lines")
good = not problems and len(ours) == len(theirs) > 100 and same and not any("not ok" in l for l in guest) and all("status 0" in s for s in status)
print("PASS" if good else "FAIL")
sys.exit(not good)
