// Plays a VGA monitor against the design under Verilator and writes the frames it sees.
//   render OUT.raw FRAMES [first=0] [step=1] [frame:ui ...]
// OUT.raw: one byte a pixel (00rrggbb), 640 x 480 a frame. "frame:ui" sets ui_in from that frame on.
// The picture is located from the sync pulses alone (48 pixels and 33 lines of back porch after the sync pulses), so a wrong
// timing shows as a shifted picture. Prints the measured line and frame lengths.
#include "Vtt_um_pettit_flying_prisms.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <map>
#include <vector>

int main(int argc, char **argv) {
  if (argc < 3) return 1;
  FILE *f = fopen(argv[1], "wb");
  int frames = atoi(argv[2]);
  int first = argc > 3 ? atoi(argv[3]) : 0, step = argc > 4 ? atoi(argv[4]) : 1;
  std::map<int, int> ev;
  for (int i = 5; i < argc; i++) { int a, b; if (sscanf(argv[i], "%d:%i", &a, &b) == 2) ev[a] = b; }

  Vtt_um_pettit_flying_prisms *d = new Vtt_um_pettit_flying_prisms;
  d->ena = 1; d->ui_in = 0; d->uio_in = 0; d->rst_n = 0; d->clk = 0;
  for (int i = 0; i < 8; i++) { d->clk ^= 1; d->eval(); }
  d->rst_n = 1;

  std::vector<unsigned char> img(640 * 480);
  int x = 0, y = 0, frame = -1, ph = 1, pv = 1, hlen = 0, vlen = 0, hcnt = 0, vcnt = 0, lit = 0;
  while (frame < frames) {
    d->clk = 1; d->eval(); d->clk = 0; d->eval();
    int o = d->uo_out, hs = o >> 7 & 1, vs = o >> 3 & 1;
    int r = (o & 1) << 1 | (o >> 4 & 1), g = (o >> 1 & 1) << 1 | (o >> 5 & 1), b = (o >> 2 & 1) << 1 | (o >> 6 & 1);
    hcnt++;
    if (frame >= 0 && x >= 0 && x < 640 && y >= 0 && y < 480) { img[y * 640 + x] = r << 4 | g << 2 | b; }
    else if (frame >= 0 && (r | g | b)) lit++;          // colour outside the visible area
    x++;
    if (hs && !ph) {                                    // end of the horizontal sync pulse
      x = -47; y++; hlen = hcnt; hcnt = 0; vcnt++;
      if (vs && !pv) {                                  // end of the vertical sync pulse
        if (frame >= first && (frame - first) % step == 0) fwrite(img.data(), 1, img.size(), f);
        y = -32; vlen = vcnt; vcnt = 0; frame++;
        if (ev.count(frame)) d->ui_in = ev[frame];
      }
      pv = vs;
    }
    ph = hs;
  }
  printf("line %d clocks, frame %d lines, %d lit pixels outside the picture\n", hlen, vlen, lit);
  fclose(f);
  return 0;
}
