/*
 * Copyright (c) 2026 Ken Pettit
 * SPDX-License-Identifier: Apache-2.0
 *
 * Flying Prisms: a VGA screen saver (640x480 @ 60 Hz, 25.175 MHz pixel clock, Tiny VGA Pmod).
 *
 * Winged glass pyramids fly from the upper left to the lower right over a slowly drifting field of stars.
 * Pulses of white light come in through the right half of the top edge or the upper part of the right edge and
 * cross the screen diagonally towards the lower left, or mirrored, from the upper left towards the lower right;
 * the first prism in a pulse's way splits it into a spectrum fan. Now and then a prism sends the light at the
 * viewer instead: a glint that grows into rings and floods the screen with color.
 *
 * There is no frame buffer and no ROM. Every pixel is a combinational function of the scan position
 * (pixel_x, pixel_y) and a handful of registers that change once a frame:
 *
 *   frame_count      counts frames: the scroll offsets of the prisms and the stars and the wing beat all
 *                    come from it, so the whole animation is a function of this one number
 *   noise            a 16-bit LFSR running at the pixel clock, sampled once a frame for the random choices
 *   pulse_head       the light pulse: the line its head has reached, in units of 16 lines (0 = no pulse)
 *   pulse_diagonal   the 45 degree line it travels on: beam_x + pixel_y = pulse_diagonal
 *   pulse_mirrored   the pulse comes from the upper left instead of the upper right
 *   hit_valid, hit_y where the pulse met a pyramid on its line (found during the scan, once a pulse)
 *   flash_radius     the flash: its radius while it grows, then a counter for the full-screen colors
 *
 * Coordinates: x grows to the right, y grows DOWN the screen (line 0 is the top line), as the scan goes.
 * Colors are 6 bits, {red[1:0], green[1:0], blue[1:0]}.
 */

`default_nettype none

module tt_um_pettit_flying_prisms (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  // ==================================================================================================
  // Constants
  // ==================================================================================================

  // 640 x 480 at 60 Hz: 800 pixel clocks a line, 525 lines a frame, both sync pulses active low.
  localparam [9:0] H_VISIBLE    = 10'd640;   // pixels 0..639 are the picture
  localparam [9:0] H_SYNC_START = 10'd656;   // 16 pixels of front porch
  localparam [9:0] H_SYNC_END   = 10'd752;   // 96 pixels of sync pulse, then 48 of back porch
  localparam [9:0] H_LAST       = 10'd799;
  localparam [9:0] V_VISIBLE    = 10'd480;   // lines 0..479 are the picture
  localparam [9:0] V_SYNC_START = 10'd490;   // 10 lines of front porch
  localparam [9:0] V_SYNC_END   = 10'd492;   // 2 lines of sync pulse, then 33 of back porch
  localparam [9:0] V_LAST       = 10'd524;

  // Colors, {red, green, blue}, 2 bits each.
  localparam [5:0] BLACK        = 6'b00_00_00;
  localparam [5:0] WHITE        = 6'b11_11_11;
  localparam [5:0] LIGHT_GRAY   = 6'b10_10_10;
  localparam [5:0] DARK_GRAY    = 6'b01_01_01;
  localparam [5:0] BLUISH_WHITE = 6'b10_10_11;
  localparam [5:0] HALO_BLUE    = 6'b01_01_10;   // the glow beside the white pulse
  // The pyramid's two visible faces. The lit left face is always the same pale cyan; the shaded
  // right face carries the hue of the glass.
  localparam [5:0] FACE_LIGHT   = 6'b01_11_11;   // left face: pale cyan, close to white
  localparam [5:0] FACE_BLUE    = 6'b00_01_11;   // right face of a blue prism
  localparam [5:0] FACE_RED     = 6'b11_00_00;   // right face of a red prism
  localparam [5:0] FACE_YELLOW  = 6'b11_11_00;   // right face of a yellow prism

  // The spectrum, by band number. Used by the fan, the flash rings and the full-screen colors.
  localparam [2:0] BAND_RED     = 3'd0;
  localparam [2:0] BAND_ORANGE  = 3'd1;
  localparam [2:0] BAND_YELLOW  = 3'd2;
  localparam [2:0] BAND_GREEN   = 3'd3;
  localparam [2:0] BAND_BLUE    = 3'd4;
  localparam [2:0] BAND_VIOLET  = 3'd5;
  localparam [2:0] BAND_WHITE   = 3'd6;

  function [5:0] spectrum_color(input [2:0] band);
    case (band)
      BAND_RED:    spectrum_color = 6'b11_00_00;
      BAND_ORANGE: spectrum_color = 6'b11_10_00;
      BAND_YELLOW: spectrum_color = 6'b11_11_00;
      BAND_GREEN:  spectrum_color = 6'b00_11_00;
      BAND_BLUE:   spectrum_color = 6'b00_01_11;
      BAND_VIOLET: spectrum_color = 6'b10_00_11;
      default:     spectrum_color = WHITE;
    endcase
  endfunction

  // ==================================================================================================
  // Inputs
  // ==================================================================================================

  wire fire_pulse_button = ui_in[0];   // launch a light pulse as soon as the last one is gone
  wire fire_flash_button = ui_in[1];   // every pulse that meets a prism becomes a flash
  wire no_random_flash   = ui_in[2];   // no random flashes (the button above still works)
  wire freeze_prisms     = ui_in[3];   // stop the frame counter: prisms, wings and stars stand still
  wire [1:0] hue_select  = ui_in[5:4]; // right face of the prisms: 0 = random per prism, 1 = blue, 2 = red, 3 = yellow

  // ==================================================================================================
  // VGA timing: the scan position
  // ==================================================================================================

  reg  [9:0] pixel_x;   // 0..799, the picture is 0..639
  reg  [9:0] pixel_y;   // 0..524, the picture is 0..479

  wire       end_of_line  = pixel_x == H_LAST;
  wire       end_of_frame = pixel_y == V_LAST;

  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      pixel_x <= 10'd0;
      pixel_y <= 10'd0;
    end else begin
      pixel_x <= end_of_line ? 10'd0 : pixel_x + 10'd1;
      if (end_of_line)
        pixel_y <= end_of_frame ? 10'd0 : pixel_y + 10'd1;
    end

  wire       visible    = pixel_x < H_VISIBLE && pixel_y < V_VISIBLE;
  wire       hsync      = ~(pixel_x >= H_SYNC_START && pixel_x < H_SYNC_END);
  wire       vsync      = ~(pixel_y >= V_SYNC_START && pixel_y < V_SYNC_END);

  // One clock long, once a frame, on the first pixel after the picture. Everything that animates changes
  // here, while nothing is being drawn, so a frame is always drawn from one consistent state.
  wire       frame_tick = pixel_x == 10'd0 && pixel_y == V_VISIBLE;

  // ==================================================================================================
  // Noise and the frame counter
  // ==================================================================================================

  // A 16-bit maximal-length LFSR (taps 16, 14, 13, 11), shifted every pixel clock. It is only LOOKED at
  // once a frame, 420000 shifts apart, so successive looks are as good as independent.
  reg  [15:0] noise;

  // The animation clock. 12 bits: it wraps after 4096 frames (68 seconds). Every scroll offset below is
  // a multiple of it taken modulo a power of two that divides 4096 times that multiple, so the picture
  // goes through the wrap without a jump.
  reg  [11:0] frame_count;

  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      noise       <= 16'hACE1;
      frame_count <= 12'd0;
    end else begin
      noise <= {noise[14:0], noise[15] ^ noise[13] ^ noise[12] ^ noise[10]};
      if (frame_tick && !freeze_prisms)
        frame_count <= frame_count + 12'd1;
    end

  // ==================================================================================================
  // The stars
  // ==================================================================================================
  //
  // The stars sit on a plane that drifts right and down, the same way as the prisms but at an eighth of
  // their speed: 1 pixel every 4 frames (15 pixels a second) and 1 line every 8 frames. Subtracting the
  // drift from the scan position gives the position ON THE PLANE of the pixel being drawn; a star that
  // belongs to a fixed place on the plane then moves across the screen by itself.
  //
  // The plane is 1024 pixels wide and 512 lines high and repeats (the subtractions wrap).

  wire [9:0] star_plane_x = pixel_x - frame_count[11:2];        // drift: 1 pixel per 4 frames
  wire [8:0] star_plane_y = pixel_y[8:0] - frame_count[11:3];   // drift: 1 line per 8 frames

  // Where is the star of this row? There is no table: the row number is scrambled into a 10-bit number
  // that looks unrelated to its neighbors'. Two cheap steps, an addition and an exclusive-or:
  //   1. multiply the row number by 37 (37 = 1 + 4 + 32, so three shifted copies added), keep 10 bits
  //   2. exclusive-or with the row number written backwards (bit 0 first)
  // The multiplication spreads the low bits upwards, the reversal brings the high bits down.
  wire [9:0] star_row_times_37 = {1'b0, star_plane_y} + {star_plane_y[7:0], 2'b0} + {star_plane_y[4:0], 5'b0};
  wire [9:0] star_row_reversed = {star_plane_y[0], star_plane_y[1], star_plane_y[2], star_plane_y[3],
                                  star_plane_y[4], star_plane_y[5], star_plane_y[6], star_plane_y[7],
                                  star_plane_y[8], star_plane_y[4]};
  wire [9:0] star_scramble     = star_row_times_37 ^ star_row_reversed;

  // Only one row in four holds a star. Which rows: add the row number's bit pairs together (and two bits
  // of the product so the choice does not repeat every 4 lines) and keep the rows where the 2-bit sum is 0.
  wire [1:0] star_row_select   = star_plane_y[1:0] + star_plane_y[3:2] + star_plane_y[5:4] + star_plane_y[7:6]
                                 + {star_plane_y[8], star_row_times_37[9]};
  wire       star_row_has_star = star_row_select == 2'd0;

  // The scramble is used three times over:
  //   all 10 bits  the star's column on the plane
  //   bit 3        a bright star: white, and two pixels wide (the column's lowest bit is then ignored)
  //   bits 3:2     the color of the others: 00 bluish, 01 light gray
  //   bits 1:0     which quarter of each 64-frame period (about a second) the star dims: the twinkle
  wire       star_is_bright    = star_scramble[3];
  wire       star_column_match = star_plane_x[9:1] == star_scramble[9:1] &&
                                 (star_plane_x[0] == star_scramble[0] || star_is_bright);
  wire       star_pixel        = star_column_match && star_row_has_star;

  wire       star_is_dimmed    = frame_count[5:4] == star_scramble[1:0];
  wire [5:0] star_color        = star_is_dimmed              ? DARK_GRAY    :
                                 star_scramble[3:2] == 2'b00 ? BLUISH_WHITE :
                                 star_is_bright              ? WHITE        : LIGHT_GRAY;

  // ==================================================================================================
  // The prisms: which one, if any, is under this pixel
  // ==================================================================================================
  //
  // The prisms live on a plane cut into tiles of 128 x 128 pixels, and the plane scrolls. A tile either
  // holds one prism or is empty; a scramble of the tile's row and column number decides that, and also
  // where in the tile the prism sits, so the flock looks irregular although nothing is stored.
  //
  // As with the stars, the scroll is subtracted from the scan position to find the pixel's position on
  // the plane. Vertically the plane moves 1 line a frame. Horizontally even tile rows move 2 pixels a
  // frame and odd tile rows 3, so neighboring rows overtake each other. (The horizontal scroll depends
  // on the tile row, so the row has to be worked out first.)
  //
  // The plane is 2048 lines high (16 tile rows) and 4096 pixels wide (32 tile columns) and repeats.

  wire [10:0] prism_plane_y     = {1'b0, pixel_y} - frame_count[10:0];       // down 1 line per frame
  wire [3:0]  tile_row          = prism_plane_y[10:7];                       // which 128-line row of tiles
  wire [6:0]  y_in_tile         = prism_plane_y[6:0];                        // 0..127 inside the tile

  // 2 x frame_count for even rows, 3 x frame_count (2x + 1x) for odd rows.
  wire [11:0] row_scroll_x      = {frame_count[10:0], 1'b0} + (tile_row[0] ? frame_count : 12'd0);
  wire [11:0] prism_plane_x     = {2'b0, pixel_x} - row_scroll_x;            // right 2 or 3 pixels per frame
  wire [4:0]  tile_column       = prism_plane_x[11:7];                       // which 128-pixel column of tiles
  wire [6:0]  x_in_tile         = prism_plane_x[6:0];                        // 0..127 inside the tile

  // The scramble of the tile number, 8 bits:
  //   1. 7 x column + 21 x row (7 = 8 - 1 and 21 = 16 + 4 + 1: shifted copies added), keep 8 bits
  //   2. exclusive-or with itself rotated by 3 bits, and with the row and column bits side by side
  wire [7:0]  tile_mix          = {tile_column, 3'b0} - {3'b0, tile_column}                         // 7 x column
                                  + {tile_row, 4'b0} + {2'b0, tile_row, 2'b0} + {4'b0, tile_row};   // 21 x row
  wire [7:0]  tile_scramble     = tile_mix ^ {tile_mix[2:0], tile_mix[7:3]} ^ {tile_row, tile_column[4:1]};

  // About 3 tiles in 8 hold a prism: when bit 7 is set, either of two bits (3 in 4); when it is clear,
  // both of two other bits (1 in 4).
  wire        tile_has_prism    = tile_scramble[7] ? (tile_scramble[0] | tile_scramble[3])
                                                   : (tile_scramble[1] & tile_scramble[4]);

  // The prism is drawn in a 64 x 64 box. The box's top left corner is 0..63 pixels right and down of
  // the tile's corner, so the box always fits in the 128 x 128 tile.
  wire [5:0]  box_offset_x      = tile_scramble[5:0];
  wire [5:0]  box_offset_y      = {tile_scramble[2:0] ^ tile_scramble[7:5], tile_scramble[5:3]};

  // Position relative to the box corner, 8 bits signed. Inside the box both are 0..63, which shows as
  // the top two bits being 00 (a negative result has bit 7 set, 64 or more has bit 6 set).
  wire [7:0]  x_from_box        = {1'b0, x_in_tile} - {2'b0, box_offset_x};
  wire [7:0]  y_from_box        = {1'b0, y_in_tile} - {2'b0, box_offset_y};
  // The hue of this tile's prism. Only the shaded right face shows it. With hue_select at 0, two
  // more bits out of the tile's scramble decide it, so a prism keeps its hue for as long as it is on
  // the screen: half of the prisms are blue, a quarter red and a quarter yellow. The bits are a mix
  // that the position offsets above do not use on their own, so the hue does not follow where the
  // prism sits in its tile. With hue_select at 1, 2 or 3 every prism has that one hue.
  //
  // Both cases are brought to the same two flags: not blue, and (if not blue) yellow rather than
  // red. The fixed settings need no decoding for that: 1 = 2'b01 has bit 1 clear (blue), 2 = 2'b10
  // has bit 1 set and bit 0 clear (red), 3 = 2'b11 has both set (yellow).
  wire        random_hue        = hue_select == 2'b00;
  wire        hue_not_blue      = random_hue ? (tile_scramble[6] ^ tile_scramble[1]) : hue_select[1];
  wire        hue_is_yellow     = random_hue ? (tile_scramble[4] ^ tile_scramble[0]) : hue_select[0];
  wire [5:0]  right_face_color  = !hue_not_blue ? FACE_BLUE : hue_is_yellow ? FACE_YELLOW : FACE_RED;

  wire        in_prism_box      = tile_has_prism && x_from_box[7:6] == 2'b00 && y_from_box[7:6] == 2'b00;

  // The prism is symmetric about the vertical line between box columns 31 and 32, so one half is
  // computed and mirrored. sprite_half_x is the distance from that center line, 0 (next to it) to 31
  // (the box edge): on the right half (columns 32..63) it is the low 5 bits as they are, on the left
  // half (columns 0..31) the low 5 bits inverted (31 - column).
  wire        on_left_half      = ~x_from_box[5];
  wire [4:0]  sprite_half_x     = x_from_box[5] ? x_from_box[4:0] : ~x_from_box[4:0];
  wire [5:0]  sprite_y          = y_from_box[5:0];                           // 0 (top of the box) .. 63

  // ==================================================================================================
  // The pyramid
  // ==================================================================================================
  //
  // A square pyramid seen in 2:1 isometric view (the usual "video game" view, where an edge of the
  // square base runs 2 pixels sideways for each pixel down). In box coordinates, with X the signed
  // distance from the center line:
  //
  //                     apex (0, 12)
  //                        /|\
  //                       / | \            the two upper edges fall 1.5 lines per pixel sideways:
  //                      /  |  \               y = 12 + 1.5 |X|
  //                     /   |   \
  //        (-22, 45)   /    |    \  (22, 45)
  //                    \    |    /         the two front base edges rise 0.5 line per pixel sideways:
  //                      \  |  /               y = 56 - 0.5 |X|
  //                        \|/
  //                   front corner (0, 56)
  //
  // The two lines meet at |X| = 22, the side corners. A pixel is in the pyramid when it is below the
  // upper edge and above the base edge. Both tests need only |X| (sprite_half_x), so the left face and
  // the right face come from the same two comparisons; the back corner of the base is hidden.

  localparam [6:0] APEX_Y         = 7'd12;
  localparam [5:0] FRONT_CORNER_Y = 6'd56;

  // 1.5 |X| = |X| + |X|/2 and 0.5 |X| = |X|/2: no multiplier.
  wire [6:0]  pyramid_top_y     = APEX_Y + {2'b0, sprite_half_x} + {3'b0, sprite_half_x[4:1]};
  wire [5:0]  pyramid_bottom_y  = FRONT_CORNER_Y - {2'b0, sprite_half_x[4:1]};

  wire        pyramid_pixel     = in_prism_box && {1'b0, sprite_y} >= pyramid_top_y
                                               && sprite_y <= pyramid_bottom_y;

  // A white outline: the ridge between the two faces (next to the center line) and the pixels exactly
  // on the two edge lines.
  wire        pyramid_outline   = sprite_half_x == 5'd0 || {1'b0, sprite_y} == pyramid_top_y
                                                        || sprite_y == pyramid_bottom_y;

  // ==================================================================================================
  // The wings
  // ==================================================================================================
  //
  // A wing is a tapered blade that starts 10 pixels from the center line (on the pyramid's face, near
  // the base) and runs out to the edge of the box, 22 pixels long. It is described along its length:
  //
  //   wing_span        0 at the root .. 21 at the tip
  //
  //   leading edge     a straight line from the root: at the root it is at box line 34; further out it
  //                    is raised by wing_lift, which depends on the beat position (below)
  //   chord            the blade's thickness measured straight down from the leading edge:
  //                    14 lines at the root, shrinking by 1 for every 2 pixels of span, 4 at the tip
  //   feathers         the trailing (lower) edge is not straight: 0, 1, 2, 3 extra lines repeating every
  //                    4 pixels of span, a sawtooth that reads as feather tips
  //
  // The beat has four positions. The leading edge rises (lift positive) or falls with the span:
  //
  //   position 0   raised high:   lift = span        (the tip is 21 lines above the root)
  //   position 1   raised:        lift = span / 2
  //   position 2   level:         lift = 0
  //   position 3   lowered:       lift = -span / 2
  //
  // Both wings beat together (the sprite is mirrored), each prism at its own phase.

  localparam [4:0] WING_ROOT_X      = 5'd10;   // distance from the center line where the wing starts
  localparam [7:0] WING_ROOT_Y      = 8'd34;   // box line of the leading edge at the root
  localparam [3:0] WING_ROOT_CHORD  = 4'd14;

  // The beat: a 3-bit phase that advances every 4 frames, plus 3 scramble bits so the prisms are not in
  // step. The phase counts 0..7; folding its upper half back (4,5,6,7 -> 3,2,1,0) turns the count into
  // a triangle 0,1,2,3,3,2,1,0: the wing goes down and comes back up, 32 frames (about half a second)
  // for a full beat.
  wire [2:0]  wing_beat_phase   = frame_count[4:2] + tile_scramble[2:0];
  wire [1:0]  wing_position     = wing_beat_phase[2] ? ~wing_beat_phase[1:0] : wing_beat_phase[1:0];

  wire [4:0]  wing_span         = sprite_half_x - WING_ROOT_X;               // only used where half_x >= 10

  // How many lines the leading edge is raised at this span (8 bits signed, negative = lowered).
  wire [7:0]  wing_lift         = wing_position == 2'd0 ?  {3'b0, wing_span}      :
                                  wing_position == 2'd1 ?  {4'b0, wing_span[4:1]} :
                                  wing_position == 2'd2 ?  8'd0                   :
                                                          -{4'b0, wing_span[4:1]};

  wire [3:0]  wing_chord        = WING_ROOT_CHORD - wing_span[4:1];          // 14 at the root .. 4 at the tip

  // Lines below the leading edge (8 bits signed; negative means the pixel is above the wing). The
  // leading edge is at line WING_ROOT_Y - wing_lift, so:
  wire [7:0]  below_leading_edge = {2'b0, sprite_y} - WING_ROOT_Y + wing_lift;

  // The trailing edge: the chord plus the feather sawtooth.
  wire [1:0]  feather_step      = wing_span[1:0];
  wire [4:0]  wing_depth        = {1'b0, wing_chord} + {3'b0, feather_step};

  wire        wing_pixel        = in_prism_box && sprite_half_x >= WING_ROOT_X
                                               && !below_leading_edge[7]                        // not above it
                                               && below_leading_edge[6:0] <= {2'b0, wing_depth};

  // Light gray shading on the white wing:
  //   feather lines   the last column of each 4-pixel feather, on the lower half of the chord only
  //   trailing edge   the lowest pixel of every column, an outline against the pyramid's light face
  wire        wing_feather_line  = feather_step == 2'd3 && below_leading_edge[6:0] > {4'b0, wing_chord[3:1]};
  wire        wing_trailing_edge = below_leading_edge[6:0] == {2'b0, wing_depth};
  wire        wing_shaded        = wing_feather_line || wing_trailing_edge;

  // ==================================================================================================
  // The light pulse
  // ==================================================================================================
  //
  // A pulse travels along a 45 degree line from the upper right towards the lower left: every pixel of
  // the line has the same x + y, and that sum, pulse_diagonal, is the line. It is also the x where the
  // line crosses the top edge; when it is above 639 the line enters through the right edge instead, at
  // y = pulse_diagonal - 639.
  //
  // A mirrored pulse, from the upper left towards the lower right, is the same pulse on a screen
  // flipped left to right. So everything about the pulse uses beam_x, which is pixel_x for an ordinary
  // pulse and 639 - pixel_x for a mirrored one, and nothing else has to know.
  //
  // The pulse is the part of the line between two screen lines: its head, which moves down 16 lines a
  // frame, and its tail 128 lines above. Because the line is at 45 degrees a screen line number is also
  // a distance along the pulse's path.

  reg  [5:0]  pulse_head;         // the head is at screen line 16 x pulse_head; 0 = no pulse in flight
  reg  [9:0]  pulse_diagonal;     // beam_x + pixel_y on the pulse's line
  reg         pulse_mirrored;     // from the upper left instead of the upper right
  reg         hit_valid;          // this pulse has met a pyramid...
  reg  [8:0]  hit_y;              // ...on this screen line

  wire [9:0]  beam_x            = pulse_mirrored ? (H_VISIBLE - 10'd1) - pixel_x : pixel_x;

  // The signed distance of this pixel from the pulse's line, counted in x + y: 0 on the line, positive
  // below and right of it (in beam coordinates), negative above and left. Moving one pixel straight
  // across the line changes it by 2. 12 bits signed.
  wire [11:0] across_line       = {2'b0, beam_x} + {2'b0, pixel_y} - {2'b0, pulse_diagonal};
  wire [10:0] across_line_abs   = across_line[11] ? -across_line[10:0] : across_line[10:0];
  wire        on_pulse_line     = across_line == 12'd0;

  // Is this screen line between the pulse's tail and its head? head - line is 0..127 there, which
  // shows as its top four bits being 0 (negative below the head, 128 or more above the tail).
  wire [10:0] lines_behind_head = {1'b0, pulse_head, 4'b0} - {1'b0, pixel_y};
  wire        pulse_in_flight   = pulse_head != 6'd0;
  wire        in_pulse_window   = pulse_in_flight && lines_behind_head[10:7] == 4'b0000;

  // The hit point. Its line is stored; its column follows from the line's equation.
  wire [9:0]  hit_x             = pulse_diagonal - {1'b0, hit_y};            // in beam coordinates
  wire [10:0] x_from_hit        = {1'b0, beam_x}  - {1'b0, hit_x};           // 11 bits signed
  wire [10:0] y_from_hit        = {1'b0, pixel_y} - {2'b0, hit_y};           // 11 bits signed
  wire [9:0]  x_from_hit_abs    = x_from_hit[10] ? -x_from_hit[9:0] : x_from_hit[9:0];
  wire [9:0]  y_from_hit_abs    = y_from_hit[10] ? -y_from_hit[9:0] : y_from_hit[9:0];

  // The pulse is going down the screen, so "after the prism" is simply "on a lower screen line".
  wire        beyond_hit        = hit_valid && !y_from_hit[10];

  // Is the pulse still passing through the prism? Same window test as above, at the hit's line. A
  // random flash may only start while this holds, so the glint appears on a prism that is lit.
  wire [10:0] hit_behind_head   = {1'b0, pulse_head, 4'b0} - {2'b0, hit_y};
  wire        pulse_on_prism    = hit_valid && hit_behind_head[10:7] == 4'b0000;

  // The white pulse itself, drawn only up to the prism that stops it:
  //   core   across_line 0 or 1: a white line 2 pixels wide
  //   halo   across_line -1 .. 2: one more pixel each side in dim blue (the core is drawn over it).
  //          Adding 1 turns the range -1..2 into 0..3, which is "all bits above the low two are 0".
  wire [11:0] across_line_plus_1 = across_line + 12'd1;
  wire        pulse_core_pixel   = in_pulse_window && !beyond_hit && across_line[11:1] == 11'd0;
  wire        pulse_halo_pixel   = in_pulse_window && !beyond_hit && across_line_plus_1[11:2] == 10'd0;

  // ==================================================================================================
  // The spectrum fan ("spray")
  // ==================================================================================================
  //
  // Beyond the prism the light continues in the same direction, spread out into colors. Seen from the
  // hit point, a pixel has
  //
  //   fan_along     how far it is along the pulse's direction of travel
  //   across_line   how far it is to the side of the pulse's line (already computed above)
  //
  // and the color depends only on the RATIO of the two, the angle off the line: a band of the fan is
  // a wedge between two fixed slopes. No division is needed, because "across / along < n/16" is the
  // same as "across < n x along / 16", and along / 16 is a shift.
  //
  // fan_along, in the same x + y units as across_line: one step along the travel direction is 1 pixel
  // down and 1 to the beam's left, which changes (y - x) by 2 and leaves (x + y) alone. With dy and dx
  // measured from the hit point, y - x = dy - dx, and since across_line = dx + dy there,
  //
  //   fan_along = dy - dx = 2 dy - across_line
  //
  // which reuses the two numbers already at hand.

  wire [11:0] fan_along         = {y_from_hit[10:0], 1'b0} - across_line;    // 12 bits signed
  wire        fan_is_ahead      = !fan_along[11];                            // not behind the hit point

  // One sixteenth of the distance along: the width, in across_line units, of one slope step of 1/16.
  wire [6:0]  fan_step          = fan_along[10:4];
  wire [8:0]  fan_step_times_3  = {2'b0, fan_step} + {1'b0, fan_step, 1'b0};

  // Which slope steps is this pixel within? (across_line_abs against 1, 2, 3, 4 steps.)
  wire        within_1_step     = across_line_abs < {4'b0, fan_step};
  wire        within_2_steps    = across_line_abs < {3'b0, fan_step, 1'b0};
  wire        within_3_steps    = across_line_abs < {2'b0, fan_step_times_3};
  wire        within_4_steps    = across_line_abs < {2'b0, fan_step, 2'b0};

  // The fan is not centered on the pulse's line: glass bends all the light one way and the violet end
  // most, so it covers 2 steps on one side of the line (slope up to 1/8) and 4 steps on the other
  // (slope up to 1/4), red at the first edge and violet at the last:
  //
  //   side where across_line is negative:   2..1 steps  red        1..0 steps  orange
  //   side where across_line is positive:   0..1 steps  yellow     1..2 green     2..3 blue     3..4 violet
  wire        fan_negative_side = across_line[11];
  wire        within_fan        = fan_negative_side ? within_2_steps : within_4_steps;
  wire [2:0]  fan_band          = fan_negative_side ? (within_1_step ? BAND_ORANGE : BAND_RED) :
                                  within_1_step     ? BAND_YELLOW :
                                  within_2_steps    ? BAND_GREEN  :
                                  within_3_steps    ? BAND_BLUE   : BAND_VIOLET;

  // The fan fades with distance. There are only four levels of each color, so the fading is done by
  // leaving pixels out in a fixed pattern: all pixels up to 256 units along, 3 in 4 up to 512, every
  // other one (a checkerboard) up to 1024, 1 in 4 beyond.
  wire        fan_fade_pattern  = fan_along[10:8] == 3'd0 ? 1'b1                      :
                                  fan_along[10:9] == 2'd0 ? (pixel_x[0] | pixel_y[0]) :
                                  fan_along[10]   == 1'b0 ? (pixel_x[0] ^ pixel_y[0]) :
                                                            (pixel_x[0] & pixel_y[0]);

  // The fan is light of the same pulse, so it is only there between the pulse's tail and head.
  wire        fan_pixel         = in_pulse_window && beyond_hit && fan_is_ahead && within_fan && fan_fade_pattern;

  // ==================================================================================================
  // The flash
  // ==================================================================================================
  //
  // Light sent straight at the viewer: a glint at the hit point that grows until it covers the screen,
  // then the whole screen in four colors, then back to the prisms. One register runs both phases:
  //
  //   flash_radius = 0            no flash
  //   1 .. 2047                   growing: this is the radius in pixels, 25% larger every frame
  //                               (1, 2, 3, 4, 6, 8, 11 ... 1734: half a second from a dot to the screen)
  //   2048 .. 4095                the flood: the top bit is set, and the value now only counts time,
  //                               64 a frame, about 30 frames; when it overflows the flash is over
  //
  // The growing shape is not a circle (that needs two multipliers) but an octagon, from the usual cheap
  // estimate of distance: the larger of |dx| and |dy| plus half the smaller.

  reg  [11:0] flash_radius;

  wire        flash_active      = flash_radius != 12'd0;
  wire        flash_flooding    = flash_radius[11];

  // Distance of this pixel from the hit point, octagon style.
  wire        x_is_larger       = x_from_hit_abs > y_from_hit_abs;
  wire [9:0]  larger_distance   = x_is_larger ? x_from_hit_abs : y_from_hit_abs;
  wire [9:0]  smaller_distance  = x_is_larger ? y_from_hit_abs : x_from_hit_abs;
  wire [10:0] octagon_distance  = {1'b0, larger_distance} + {2'b0, smaller_distance[9:1]};

  // How far inside the edge of the flash this pixel is (13 bits signed, negative = outside).
  wire [12:0] inside_edge       = {1'b0, flash_radius} - {2'b0, octagon_distance};
  wire        in_flash_disc     = flash_active && !inside_edge[12];

  // The disc is made of rings: counting inwards from the edge red, orange, yellow, green, blue,
  // violet, and white for everything further in. The rings get wider as the disc grows, so that it
  // looks like one object coming closer and not like ripples: 4 pixels wide while the radius is below
  // 64, 16 pixels below 256, 64 pixels after that. The ring number is the depth divided by that width.
  wire [5:0]  ring_number       = flash_radius[11:6] == 6'd0 ? inside_edge[7:2] :      // depth / 4
                                  flash_radius[11:8] == 4'd0 ? inside_edge[9:4] :      // depth / 16
                                                               inside_edge[11:6];      // depth / 64
  wire [2:0]  ring_band         = ring_number >= 6'd6 ? BAND_WHITE : ring_number[2:0];

  // Four thin white rays, a cross through the hit point reaching twice the radius: the pixels within 1
  // of the horizontal or the vertical through the center (the smaller distance is 0 or 1).
  wire        flash_ray_pixel   = flash_active && smaller_distance[9:1] == 9'd0
                                               && {3'b0, larger_distance} < {flash_radius, 1'b0};

  // The flood: bits 10:9 of the counter step through four colors, 8 frames each.
  wire [1:0]  flood_step        = flash_radius[10:9];
  wire [2:0]  flood_band        = flood_step == 2'd0 ? BAND_RED   :
                                  flood_step == 2'd1 ? BAND_BLUE  :
                                  flood_step == 2'd2 ? BAND_GREEN : BAND_ORANGE;

  // The last 4 frames of the flood dissolve back to the picture: the color is drawn on every other
  // pixel only, and in the first 2 of those frames also on half of the remaining ones (3 pixels in 4).
  wire        flood_dissolving  = flash_radius[10:8] == 3'd7;
  wire        checkerboard      = pixel_x[0] ^ pixel_y[0];
  wire        coarse_checker    = pixel_x[1] ^ pixel_y[1];
  wire        flood_pixel       = !flood_dissolving || checkerboard || (!flash_radius[7] && coarse_checker);

  // Next value: 25% growth plus 1 while growing (the plus 1 gets it started from 1), 64 a frame while
  // flooding. 13 bits, so that the carry out of the top marks the end of the flood.
  wire [12:0] flash_radius_next = flash_flooding ? {1'b0, flash_radius} + 13'd64
                                                 : {1'b0, flash_radius} + {3'b0, flash_radius[11:2]} + 13'd1;

  // ==================================================================================================
  // The pulse and flash registers
  // ==================================================================================================

  // Random decisions, each taken once a frame from different bits of the noise:
  //   a new pulse      1 chance in 32 per frame while none is in flight (one about every half second)
  //   a flash          1 chance in 64 per frame while a pulse is on a prism (about 3 a minute)
  wire        launch_pulse      = fire_pulse_button || noise[4:0] == 5'd0;
  wire        random_flash      = !no_random_flash && noise[11:6] == 6'd0;

  // A flash only ever starts where a pulse is passing through a prism, so it is always centered on a
  // prism that is on the screen. The flash button does not start one by itself: it turns the odds
  // into a certainty, so that every hit becomes a flash at the next frame. Held high it therefore
  // gives one flash per hit, each at its own prism, and not the same flash over and over (the pulse
  // has left the screen by the time a flash ends, so one hit cannot flash twice).
  wire        start_flash       = pulse_on_prism && pulse_in_flight && (fire_flash_button || random_flash);

  // The pulse leaves the screen when its tail is past the bottom: head at line 640, tail at 512.
  localparam [5:0] PULSE_HEAD_LAST = 6'd40;

  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      pulse_head     <= 6'd0;
      pulse_mirrored <= 1'b0;
      pulse_diagonal <= 10'd400;
      hit_valid      <= 1'b0;
      hit_y          <= 9'd200;
      flash_radius   <= 12'd0;
    end else begin

      // The hit. The scan meets the pixels of the pulse's line from the top down, which is the order
      // the light meets them, so the first pyramid pixel found on the line is where the light strikes.
      // It only counts on the part of the line the pulse is on right now (in_pulse_window), and it is
      // taken once a pulse and then kept: a prism that drifts onto the line behind or ahead of the
      // pulse does nothing, and the fan keeps the place where the light really went through. During a
      // flash the hit point is the flash's center and must not move.
      if (!flash_active && on_pulse_line && visible && in_pulse_window && pyramid_pixel && !hit_valid) begin
        hit_valid <= 1'b1;
        hit_y     <= pixel_y[8:0];
      end

      if (frame_tick) begin

        // The pulse: move the head down 16 lines, or launch a new one. No launch during a flash,
        // because the flash is centered on the old pulse's hit point.
        if (pulse_in_flight)
          pulse_head <= pulse_head == PULSE_HEAD_LAST ? 6'd0 : pulse_head + 6'd1;
        else if (!flash_active && launch_pulse) begin
          pulse_head     <= 6'd1;
          // 320 .. 831: through the top edge at x = 320..639 (the right half), or through the right
          // edge at y = 0..192 (its upper part). Mirrored pulses: the same on the left.
          pulse_diagonal <= {1'b0, noise[13:5]} + 10'd320;
          pulse_mirrored <= noise[14];
          hit_valid      <= 1'b0;
        end

        // The flash: step it, or start one.
        if (flash_active)
          flash_radius <= flash_radius_next[12] ? 12'd0 : flash_radius_next[11:0];
        else if (start_flash)
          flash_radius <= 12'd1;
      end
    end

  // ==================================================================================================
  // The color of this pixel
  // ==================================================================================================
  //
  // Painted back to front: each line below overrides the ones above it, so the last one that applies
  // wins. The left wing is in front of the pyramid and the right wing behind it, which is all the
  // depth there is.

  wire        wing_in_front     = wing_pixel && (on_left_half || !pyramid_pixel);

  reg  [5:0]  color;   // {red, green, blue}

  always @* begin
    color = BLACK;

    if (star_pixel)
      color = star_color;

    if (fan_pixel)
      color = spectrum_color(fan_band);

    if (pulse_halo_pixel)
      color = HALO_BLUE;

    if (pulse_core_pixel)
      color = WHITE;

    if (wing_in_front)
      color = wing_shaded ? LIGHT_GRAY : WHITE;
    else if (pyramid_pixel)
      color = pyramid_outline ? WHITE      :
              on_left_half    ? FACE_LIGHT : right_face_color;

    if (in_flash_disc && !flash_flooding)
      color = spectrum_color(ring_band);

    if (flash_ray_pixel && !flash_flooding)
      color = WHITE;

    if (flash_flooding && flood_pixel)
      color = spectrum_color(flood_band);

    if (!visible)
      color = BLACK;       // the monitor needs black during blanking
  end

  // ==================================================================================================
  // Outputs
  // ==================================================================================================

  // Registered, so the pins change together, one clock after the scan position. The sync pulses go
  // through the same register and stay aligned with the picture.
  // Tiny VGA Pmod pin order: {hsync, blue[0], green[0], red[0], vsync, blue[1], green[1], red[1]}
  reg  [7:0]  vga_pins;

  always @(posedge clk or negedge rst_n)
    if (!rst_n)
      vga_pins <= 8'b1000_1000;     // both syncs idle high, black
    else
      vga_pins <= {hsync, color[0], color[2], color[4], vsync, color[1], color[3], color[5]};

  assign uo_out  = vga_pins;
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;            // the bidirectional pins are not used: all inputs

  // Inputs that are not used (keeps the linter quiet).
  wire _unused = &{ena, uio_in, ui_in[7:6], 1'b0};

endmodule
