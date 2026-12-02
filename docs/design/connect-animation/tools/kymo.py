import sys, numpy as np, subprocess
path, size, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
raw = np.fromfile(path, dtype=np.uint8); n = raw.size // (size*size*3)
fr = raw[:n*size*size*3].reshape(n, size, size, 3)
lum = fr.astype(np.float32) @ np.array([.299,.587,.114], dtype=np.float32)
g0 = 0.102*size; cell = 0.796*size/80
# find column centers by horizontal profile around chosen columns
prof = lum[:, int(g0):int(size-g0), :].mean(axis=(0,1))
cols = [12, 30, 50, 72]
strips = []
for c in cols:
    xc = g0 + (c+0.5)*cell
    lo, hi = int(xc - cell/2), int(xc + cell/2)
    xb = lo + int(np.argmax(prof[lo:hi]))
    k = fr[:, :, xb, :]            # n, h, 3  -> time x row
    k = np.transpose(k, (1, 0, 2))  # h, n, 3
    k = np.repeat(k, 6, axis=1)
    strips.append(k); strips.append(np.full((size, 4, 3), 255, np.uint8))
img = np.concatenate(strips, axis=1)
h, w, _ = img.shape
p = subprocess.run(['ffmpeg','-v','error','-y','-f','rawvideo','-pix_fmt','rgb24','-s',f'{w}x{h}','-i','-',out], input=img.tobytes())
print(w, h)
