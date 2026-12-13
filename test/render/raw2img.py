#!/usr/bin/env python3
"""raw2img.py IN.raw OUT.(gif|png) [--scale F] [--cols N] [--ms N]
Frames from render (one byte a pixel, 00rrggbb) to an animated GIF, or to a PNG contact sheet."""
import sys
from PIL import Image

args = sys.argv[1:]
opt = {"--scale": 1.0, "--cols": 4, "--ms": 33}
for key in list(opt):
    if key in args:
        i = args.index(key)
        opt[key] = type(opt[key])(args[i + 1])
        del args[i:i + 2]
src, out = args
W, H = 640, 480
lut = bytes(c for v in range(256) for c in ((v >> 4 & 3) * 85, (v >> 2 & 3) * 85, (v & 3) * 85))
data = open(src, "rb").read()
frames = []
for i in range(len(data) // (W * H)):
    im = Image.frombytes("P", (W, H), data[i * W * H:(i + 1) * W * H])
    im.putpalette(lut)
    if opt["--scale"] != 1.0:
        im = im.resize((int(W * opt["--scale"]), int(H * opt["--scale"])), Image.NEAREST)
    frames.append(im)
if out.endswith(".gif"):
    frames[0].save(out, save_all=True, append_images=frames[1:], duration=opt["--ms"], loop=0)
else:
    cols = min(opt["--cols"], len(frames))
    w, h = frames[0].size
    sheet = Image.new("RGB", (cols * (w + 4), -(-len(frames) // cols) * (h + 4)), (40, 40, 40))
    for i, im in enumerate(frames):
        sheet.paste(im.convert("RGB"), (i % cols * (w + 4) + 2, i // cols * (h + 4) + 2))
    sheet.save(out)
print(out, len(frames), "frames")
