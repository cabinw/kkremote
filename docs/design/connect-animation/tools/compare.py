import json, sys
a = json.load(open('ref.json')); b = json.load(open(sys.argv[1] + '.json'))
keys = ["all", "L", "R", "topmid", "midlow", "bottom", "vstreak"]
print("t     " + " ".join(f"{k:>15}" for k in keys))
for i in range(0, len(a['all']), 3):
    print(f"{i/30:4.2f}  " + " ".join(f"{a[k][i]:7.1f}/{b[k][i]:<7.1f}" if k != 'vstreak' else f"{a[k][i]:7.2f}/{b[k][i]:<7.2f}" for k in keys))
# peak timing summary
for k in keys:
    ia = max(range(len(a[k])), key=lambda i: a[k][i]); ib = max(range(len(b[k])), key=lambda i: b[k][i])
    print(f"{k:8s} peak ref {ia/30:.2f}s ({a[k][ia]:.1f})  mine {ib/30:.2f}s ({b[k][ib]:.1f})")
