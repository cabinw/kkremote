"""Per-frame timing metrics for the dot-rain effect.

usage: uv run --with numpy analyze.py <frames.rgb> <size> [label]
frames.rgb: concatenated raw rgb24 frames, each size x size (full 1080 canvas scaled).
Grid occupies 0.102..0.898 of the frame.
"""
import sys, json
import numpy as np

path, size = sys.argv[1], int(sys.argv[2])
label = sys.argv[3] if len(sys.argv) > 3 else path
raw = np.fromfile(path, dtype=np.uint8)
n = raw.size // (size * size * 3)
fr = raw[: n * size * size * 3].reshape(n, size, size, 3).astype(np.float32)
lum = fr @ np.array([0.299, 0.587, 0.114], dtype=np.float32)  # n,h,w
g0, g1 = int(0.102 * size), int(0.898 * size)
G = lum[:, g0:g1, g0:g1]
gs = G.shape[1]
cell = gs / 80.0

def reg(x0, x1, y0, y1):
    return G[:, int(y0 * gs):int(y1 * gs), int(x0 * gs):int(x1 * gs)]

regions = {
    "L": (0.0, 0.15, 0.1, 0.55),
    "R": (0.85, 1.0, 0.35, 0.9),
    "topmid": (0.3, 0.7, 0.0, 0.4),
    "midlow": (0.3, 0.7, 0.5, 0.75),
    "bottom": (0.0, 1.0, 0.82, 1.0),
}
out = {k: reg(*v).mean(axis=(1, 2)) for k, v in regions.items()}
out["lit_topmid"] = (reg(*regions["topmid"]) > 60).mean(axis=(1, 2))
out["all"] = G.mean(axis=(1, 2))

# streak elongation: vertical similarity at half-cell lag, relative to horizontal half-cell lag
lag = max(1, int(round(cell / 2)))
def corr(a, b):
    a = a - a.mean(axis=(1, 2), keepdims=True); b = b - b.mean(axis=(1, 2), keepdims=True)
    return (a * b).mean(axis=(1, 2)) / (np.sqrt((a * a).mean(axis=(1, 2)) * (b * b).mean(axis=(1, 2))) + 1e-6)
T = reg(0.2, 0.8, 0.0, 0.6)
out["vstreak"] = corr(T[:, lag:, :], T[:, :-lag, :])

# downward displacement (px per frame, in cells) between consecutive frames
disp = [0.0]
for i in range(1, n):
    a, b = T[i - 1], T[i]
    best, bs = -9, 0
    maxs = int(cell * 4)
    for s in range(0, maxs + 1):
        if s == 0:
            c = np.corrcoef(a.ravel(), b.ravel())[0, 1]
        else:
            c = np.corrcoef(a[:-s].ravel(), b[s:].ravel())[0, 1]
        if c > best:
            best, bs = c, s
    disp.append(bs / cell)
out["disp_cells"] = np.array(disp)

res = {k: [round(float(x), 3) for x in v] for k, v in out.items()}
json.dump(res, open(label + ".json", "w"))
keys = ["all", "L", "R", "topmid", "lit_topmid", "midlow", "bottom", "vstreak", "disp_cells"]
print("t     " + " ".join(f"{k:>9}" for k in keys))
for i in range(n):
    print(f"{i/30:5.2f} " + " ".join(f"{res[k][i]:9.3f}" for k in keys))
