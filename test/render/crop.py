#!/usr/bin/env python3
"""crop.py IN.raw OUT.png x y w h scale : the same window of every frame, enlarged, side by side."""
import sys
from PIL import Image
src, out = sys.argv[1:3]
x, y, w, h, s = map(int, sys.argv[3:8])
W, H = 640, 480
lut = bytes(c for v in range(256) for c in ((v >> 4 & 3) * 85, (v >> 2 & 3) * 85, (v & 3) * 85))
data = open(src, "rb").read()
n = len(data) // (W * H)
sheet = Image.new("RGB", (n * (w * s + 4), h * s), (60, 60, 60))
for i in range(n):
    im = Image.frombytes("P", (W, H), data[i * W * H:(i + 1) * W * H]); im.putpalette(lut)
    sheet.paste(im.convert("RGB").crop((x, y, x + w, y + h)).resize((w * s, h * s), Image.NEAREST), (i * (w * s + 4), 0))
sheet.save(out)
