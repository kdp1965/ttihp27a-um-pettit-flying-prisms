## How it works

Flying Prisms is a VGA screen saver (640 x 480 at 60 Hz, 64 colors) in the spirit of the winged toasters of
the 1990s. Glass pyramids with flapping wings fly from the upper left of the screen to the lower right over a field of stars that drifts slowly the same way. Pulses
of white light come in from the upper right (through the right half of the top edge or the upper part of the right edge) or,
mirrored, from the upper left, and cross the screen diagonally; when a
pulse meets a prism it comes out the other side as a fan of red, orange, yellow, green, blue and violet. Once in a while a prism sends the light at the viewer
instead: a glint appears on the prism, grows into colored rings within half a second and floods the whole
screen red, blue, green and orange before the prisms return.

![A pulse meets a prism, the spectrum, then a flash (every 10th frame, from the RTL)](preview.png)

There is no frame buffer and no ROM: every pixel is computed from the beam position and about 90 flip-flops.

- **Prisms.** The plane is cut in 128 x 128 pixel tiles that scroll one line down a frame and 2 or 3 pixels
  right (alternate rows). A hash of the tile number decides whether the tile holds a prism, where in the tile it
  sits and the phase of its wing beat. The pyramid is drawn in 2:1 isometric view from two inequalities on the
  distance to its center line; a wing is a tapered blade with a sawtooth trailing edge, in four positions.
- **Stars.** A plane that moves an eighth as fast as the prisms. One row in four holds a star; a scramble of
  the row number gives its column, its color (white, gray or bluish, the white ones two pixels wide) and the
  quarter of each second in which it dims.
- **Light pulse.** A pulse is a 45 degree line `x + y = c` (c random from 320 to 831: it enters through the right
  half of the top edge or the upper 192 lines of the right edge) and a head line that advances 16 lines a frame, 128 lines long. The scan meets the pixels of that
  line from the top down, so the first pyramid pixel on it is latched as the hit point: above it the pulse is
  white, below it the fan opens with slopes from -1/8 to +1/4 across the line, six bands, dithered away with
  distance. Half of the pulses are mirrored left to right: they come from the upper left.
- **Flash.** An octagon centered on the hit point whose radius grows 25% a frame, in rings of the six colors
  around a white core, with a thin cross of rays; when it has passed the screen, four flat colors of 8 frames
  each.
- **Chance.** A 16-bit LFSR running at the pixel clock, sampled once a frame, launches the pulses, picks their
  line and decides the flashes.

## How to test

Connect a Tiny VGA Pmod to the output port and a monitor to it, set the clock to 25.175 MHz (25 MHz works) and
reset. The picture runs by itself.

| input | effect |
|---|---|
| `ui[0]` | fire a light pulse as soon as the previous one has left |
| `ui[1]` | every pulse that meets a prism becomes a flash |
| `ui[2]` | no random flashes (the full-screen color changes can be unpleasant; `ui[1]` still works) |
| `ui[3]` | freeze the prisms |
| `ui[5:4]` | hue of the prisms' right face: 0 = blue, red or yellow at random per prism, 1 = all blue, 2 = all red, 3 = all yellow |

`test/render` plays a monitor against the design under Verilator and writes the frames as a GIF or a contact
sheet (`make demo`, `make sheet`).

## External hardware

[Tiny VGA Pmod](https://github.com/mole99/tiny-vga) on the output port, a VGA monitor.
