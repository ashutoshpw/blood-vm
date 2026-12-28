"""Judges a transcript of tests/mmds.sh: mmds.py TRANSCRIPT."""
import json
import sys

counts, same, bad = {}, 0, False
for line in open(sys.argv[1], errors="replace"):
    head, _, report = line.partition(" metrics| ")
    if report:
        sums = counts.setdefault(head, {})
        for name, n in json.loads(report)["mmds"].items():
            sums[name] = sums.get(name, 0) + n
        continue
    same += line.rstrip().endswith(" same")
    bad |= "not ok" in line or "forbidden" in line or "crash" in line
    print(line[:400].rstrip())
for head, sums in counts.items():
    print(head, {name: n for name, n in sums.items() if n})
# Segments, polls and complaints of the guest's kernel depend on timing, these don't.
for name in ["rx_invalid_token", "rx_no_token", "rx_accepted_err"]:
    for v in ["v1", "v2"]:
        if counts[f"{v} bloodvm"][name] != counts[f"{v} firecracker"][name]:
            print("DIFFERENT", v, name)
            bad = True
good = same == 6 and not bad and counts["v1 bloodvm"]["rx_no_token"] > 0
print("PASS" if good else "FAIL")
sys.exit(not good)
