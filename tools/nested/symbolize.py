"""symbolize.py SYSTEM_MAP ADDRESS...: names the kernel function at each decimal or 0x address."""
import bisect, sys
syms = sorted((int(a, 16), n) for a, _, n in (l.split() for l in open(sys.argv[1])))
for a in sys.argv[2:]:
    v = int(a, 0); i = bisect.bisect_right(syms, (v, "~")) - 1
    print(hex(v), "%s+%#x" % (syms[i][1], v - syms[i][0]))
