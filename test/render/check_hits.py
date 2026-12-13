#!/usr/bin/env python3
"""check_hits.py IN.raw : every frame that shows fan colours must have had, within the last 12 frames, a frame
where the fan's topmost pixel was within 40 pixels of a pyramid pixel (the fan starts at a prism)."""
import sys
W, H = 640, 480
FAN = {0x30, 0x38, 0x3c, 0x0c, 0x23}        # red orange yellow green violet (blue 0x07 is also a prism face)
FACE = {0x1f, 0x07}
f = open(sys.argv[1], "rb")
i = 0; last_ok = -99; bad = []; fans = 0; starts = 0; prev_fan = False
while True:
    fr = f.read(W * H)
    if len(fr) < W * H:
        break
    if fr.count(0x30) > 100000 or fr.count(0x3f) > 100000 or fr.count(0x0c) > 100000 or fr.count(0x38) > 100000 or fr.count(0x07) > 100000:
        i += 1; prev_fan = False; continue           # flash
    top = next((j for j in range(0, W * H) if fr[j] in FAN and fr[j + 1] in FAN and fr[j+2] in FAN), None)
    if top is not None:
        fans += 1
        if not prev_fan: starts += 1
        x, y = top % W, top // W
        near = any(fr[yy * W + xx] in FACE for yy in range(max(0, y - 40), min(H, y + 8)) for xx in range(max(0, x - 40), min(W, x + 40)))
        if near: last_ok = i
        if i - last_ok > 12: bad.append(i)
    prev_fan = top is not None
    i += 1
print(f"{i} frames, {fans} with a fan, {starts} fans, {len(bad)} frames with a fan that did not start at a prism", bad[:20])
