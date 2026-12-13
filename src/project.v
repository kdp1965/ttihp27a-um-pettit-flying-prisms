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
 * viewer instead: a glint that grows into rings and floods the screen with colour.
 *
 * Everything is a function of the beam position and a handful of registers (no frame buffer, no ROM):
 *   k         frame counter: scroll offsets (2 and 3 pixels a frame by row, 1 line a frame), the wing flap
 *             and the drift of the stars
 *   lfsr      16-bit noise, sampled once a frame
 *   hq, bc    the light pulse: head line / 16 and its 45 degree line x + y = bc (x mirrored when bdir is set)
 *   hit_y     where the pulse met a pyramid on its line (found during the scan, once a pulse)
 *   r         flash radius (grows 25% a frame), then the counter of the flood phase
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

  wire fire_beam  = ui_in[0];   // launch a pulse as soon as the last one is gone
  wire fire_flash = ui_in[1];   // start a flash now
  wire no_flash   = ui_in[2];   // no random flashes
  wire freeze     = ui_in[3];   // stop the prisms

  // ------------------------------------------------------------------ VGA timing
  reg [9:0] hc, vc;
  wire hmax = hc == 10'd799;
  wire vmax = vc == 10'd524;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      hc <= 0;
      vc <= 0;
    end else begin
      hc <= hmax ? 10'd0 : hc + 10'd1;
      if (hmax) vc <= vmax ? 10'd0 : vc + 10'd1;
    end

  wire vis   = hc < 10'd640 && vc < 10'd480;
  wire hsync = ~(hc >= 10'd656 && hc < 10'd752);
  wire vsync = ~(vc >= 10'd490 && vc < 10'd492);
  wire tick  = hc == 10'd0 && vc == 10'd480;      // once a frame, at the start of the vertical blanking

  // ------------------------------------------------------------------ noise and the frame counter
  reg [15:0] lfsr;
  reg [11:0] k;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      lfsr <= 16'hACE1;
      k    <= 0;
    end else begin
      lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
      if (tick && !freeze) k <= k + 12'd1;
    end

  // ------------------------------------------------------------------ the stars
  // A plane that drifts the same way as the prisms at an eighth of their speed (1 pixel in 4 frames, 1 line
  // in 8). One row in four holds a star; a scramble of the row number is its column, colour and twinkle.
  wire [9:0] stx = hc - k[11:2];
  wire [8:0] sty = vc[8:0] - k[11:3];
  wire [9:0] stm = {1'b0, sty} + {sty[7:0], 2'b0} + {sty[4:0], 5'b0};                   // 37 sty
  wire [9:0] sth = stm ^ {sty[0], sty[1], sty[2], sty[3], sty[4], sty[5], sty[6], sty[7], sty[8], sty[4]};
  wire [1:0] sts = sty[1:0] + sty[3:2] + sty[5:4] + sty[7:6] + {sty[8], stm[9]};
  wire       star = stx[9:1] == sth[9:1] && (stx[0] == sth[0] || sth[3]) && sts == 2'd0;   // bright ones are 2 wide
  wire       twinkle = k[5:4] == sth[1:0];
  wire [5:0] star_rgb = twinkle ? 6'b01_01_01 : sth[3:2] == 2'd0 ? 6'b10_10_11 : sth[3] ? 6'b11_11_11 : 6'b10_10_10;

  // ------------------------------------------------------------------ the prisms
  // The plane is cut in 128 x 128 tiles that scroll; a hash of the tile number says whether it holds a prism
  // and where in the tile. Odd rows scroll 3 pixels a frame, even rows 2.
  wire [10:0] v    = {1'b0, vc} - k[10:0];
  wire [3:0]  row  = v[10:7];
  wire [6:0]  ly   = v[6:0];
  wire [11:0] off  = {k[10:0], 1'b0} + (row[0] ? k : 12'd0);
  wire [11:0] u    = {2'b0, hc} - off;
  wire [4:0]  col  = u[11:7];
  wire [6:0]  lx   = u[6:0];

  wire [7:0] m  = {col, 3'b0} - {3'b0, col} + {row, 4'b0} + {2'b0, row, 2'b0} + {4'b0, row};  // 7 col + 21 row
  wire [7:0] h  = m ^ {m[2:0], m[7:3]} ^ {row, col[4:1]};
  wire       present = h[7] ? (h[0] | h[3]) : (h[1] & h[4]);
  wire [5:0] offx = h[5:0];
  wire [5:0] offy = {h[2:0] ^ h[7:5], h[5:3]};

  wire [7:0] lxp = {1'b0, lx} - {2'b0, offx};     // position in the 64 x 64 sprite box
  wire [7:0] syp = {1'b0, ly} - {2'b0, offy};
  wire       in_box = present && lxp[7:6] == 2'b00 && syp[7:6] == 2'b00;
  wire       left   = ~lxp[5];
  wire [4:0] ax     = lxp[5] ? lxp[4:0] : ~lxp[4:0];   // distance from the centre line
  wire [5:0] sy     = syp[5:0];

  // Pyramid in 2:1 isometric view: apex (0,12), base corners (-22,45) (0,56) (22,45).
  wire [6:0] ptop = 7'd12 + {2'b0, ax} + {3'b0, ax[4:1]};
  wire [5:0] pbot = 6'd56 - {2'b0, ax[4:1]};
  wire       pyr  = in_box && {1'b0, sy} >= ptop && sy <= pbot;
  wire       pedge = ax == 5'd0 || {1'b0, sy} == ptop || sy == pbot;

  // Wings: a tapered blade from the base edge outwards, 4 positions.
  wire [2:0] ph  = k[4:2] + h[2:0];
  wire [1:0] fl  = ph[2] ? ~ph[1:0] : ph[1:0];
  wire [4:0] wx  = ax - 5'd10;
  wire [7:0] lift = fl == 2'd0 ? {3'b0, wx} :
                    fl == 2'd1 ? {4'b0, wx[4:1]} :
                    fl == 2'd2 ? 8'd0 : -{4'b0, wx[4:1]};
  wire [3:0] th  = 4'd14 - wx[4:1];                // chord 14 at the root, 4 at the tip
  wire [7:0] we  = {2'b0, sy} - 8'd34 + lift;
  wire [4:0] wlim = {1'b0, th} + {3'b0, wx[1:0]};  // feathers: a sawtooth trailing edge
  wire       wing = in_box && ax >= 5'd10 && !we[7] && we[6:0] <= {2'b0, wlim};
  wire       wshade = (wx[1:0] == 2'd3 && we[6:0] > {4'b0, th[3:1]}) || we[6:0] == {2'b0, wlim};

  // ------------------------------------------------------------------ the light pulse
  // It travels down the line x + y = bc: ds is the distance across the line, the line number the distance
  // along it. The scan meets the line's pixels top to bottom, so the first pyramid pixel met is the hit.
  reg  [5:0] hq;            // head line / 16; 0 = no pulse
  reg  [9:0] bc;            // where the line crosses the top edge
  reg        bdir;          // 1: mirrored, from the upper left towards the lower right
  reg        hit_valid;
  reg  [8:0] hit_y;

  // Everything about the pulse is computed with bx for the column: a mirrored pulse is the same pulse on a
  // mirrored screen.
  wire [9:0]  bx = bdir ? 10'd639 - hc : hc;

  wire [9:0]  hit_x = bc - {1'b0, hit_y};
  wire [10:0] dxs = {1'b0, bx} - {1'b0, hit_x};
  wire [10:0] dys = {1'b0, vc} - {2'b0, hit_y};
  wire [9:0]  adx = dxs[10] ? -dxs[9:0] : dxs[9:0];
  wire [9:0]  ady = dys[10] ? -dys[9:0] : dys[9:0];

  wire [11:0] ds  = {2'b0, bx} + {2'b0, vc} - {2'b0, bc};     // across the line, positive below it
  wire [10:0] ads = ds[11] ? -ds[10:0] : ds[10:0];
  wire        on_line = ds == 12'd0;

  wire [10:0] win    = {1'b0, hq, 4'b0} - {1'b0, vc};
  wire        in_win = hq != 6'd0 && win[10:7] == 4'b0000;   // the pulse is 128 lines long
  wire        past   = hit_valid && !dys[10];                // below the hit
  wire [10:0] hwin = {1'b0, hq, 4'b0} - {2'b0, hit_y};
  wire        on_prism = hit_valid && hwin[10:7] == 4'b0000;   // the pulse is still on the prism

  wire [11:0] ds1 = ds + 12'd1;
  wire beam_core = in_win && !past && ds[11:1] == 11'd0;
  wire beam_halo = in_win && !past && ds1[11:2] == 10'd0;

  // The spectrum fan: fp is the distance from the hit along the line (in the same units as ds), the six bands
  // lie between slopes -1/8 and +1/4 across it.
  wire [11:0] fp  = {dys[10:0], 1'b0} - ds;
  wire [6:0]  fa  = fp[10:4];
  wire [8:0]  fa3 = {2'b0, fa} + {1'b0, fa, 1'b0};
  wire lt1 = ads < {4'b0, fa};
  wire lt2 = ads < {3'b0, fa, 1'b0};
  wire lt3 = ads < {2'b0, fa3};
  wire lt4 = ads < {2'b0, fa, 2'b0};
  wire fan_dither = fp[10:8] == 3'd0 ? 1'b1 :
                    fp[10:9] == 2'd0 ? (hc[0] | vc[0]) :
                    fp[10]   == 1'b0 ? (hc[0] ^ vc[0]) : (hc[0] & vc[0]);
  wire spray = in_win && past && !fp[11] && (ds[11] ? lt2 : lt4) && fan_dither;
  wire [2:0] spray_idx = ds[11] ? (lt1 ? 3'd1 : 3'd0) :
                         lt1 ? 3'd2 : lt2 ? 3'd3 : lt3 ? 3'd4 : 3'd5;

  // ------------------------------------------------------------------ the flash
  reg  [11:0] r;            // 0 = idle; below 2048 the radius; from 2048 the flood counter
  wire        flood = r[11];
  wire [9:0]  dmx = adx > ady ? adx : ady;
  wire [9:0]  dmn = adx > ady ? ady : adx;
  wire [10:0] oct  = {1'b0, dmx} + {2'b0, dmn[9:1]};          // octagon
  wire [12:0] re   = {1'b0, r} - {2'b0, oct};
  wire        in_disc = r != 12'd0 && !re[12];
  wire [5:0]  rq  = r[11:6] == 6'd0 ? re[7:2] : r[11:8] == 4'd0 ? re[9:4] : re[11:6];
  wire [2:0]  ring_idx = rq >= 6'd6 ? 3'd6 : rq[2:0];
  wire        ray = r != 12'd0 && dmn[9:1] == 9'd0 && {3'b0, dmx} < {r, 1'b0};
  wire [2:0]  flood_idx = r[10:9] == 2'd0 ? 3'd0 : r[10:9] == 2'd1 ? 3'd4 : r[10:9] == 2'd2 ? 3'd3 : 3'd1;
  wire        flood_on = r[10:8] != 3'd7 || (hc[0] ^ vc[0]) || (r[7] ? 1'b0 : hc[1] ^ vc[1]);   // thins out at the end

  wire [12:0] r_grow = flood ? {1'b0, r} + 13'd64 : {1'b0, r} + {3'b0, r[11:2]} + 13'd1;

  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      hq <= 0;
      bdir <= 0;
      bc <= 10'd400;
      hit_valid <= 0;
      hit_y <= 9'd200;
      r <= 0;
    end else begin
      // The hit: the first pyramid pixel the scan meets on the part of the line the pulse is on right now.
      // It is taken once a pulse and kept, so a prism that drifts onto the line behind or ahead of the pulse
      // does nothing, and the fan keeps the place where the light really went through.
      if (r == 12'd0 && on_line && vis && in_win && pyr && !hit_valid) begin
        hit_valid <= 1'b1;
        hit_y <= vc[8:0];
      end

      if (tick) begin
        if (hq != 6'd0) hq <= hq == 6'd40 ? 6'd0 : hq + 6'd1;
        else if (r == 12'd0 && (fire_beam || lfsr[4:0] == 5'd0)) begin
          hq <= 6'd1;
          bc <= {1'b0, lfsr[13:5]} + 10'd320;      // enters through the top edge at x = 320..639 or the
                                                   // right edge at y = 0..192
          bdir <= lfsr[14];
          hit_valid <= 1'b0;
        end

        if (r != 12'd0) r <= r_grow[12] ? 12'd0 : r_grow[11:0];
        else if (fire_flash || (!no_flash && on_prism && hq != 6'd0 && lfsr[11:6] == 6'd0)) r <= 12'd1;
      end
    end

  // ------------------------------------------------------------------ colour
  function [5:0] pal(input [2:0] i);
    case (i)
      3'd0: pal = 6'b11_00_00;   // red
      3'd1: pal = 6'b11_10_00;   // orange
      3'd2: pal = 6'b11_11_00;   // yellow
      3'd3: pal = 6'b00_11_00;   // green
      3'd4: pal = 6'b00_01_11;   // blue
      3'd5: pal = 6'b10_00_11;   // violet
      default: pal = 6'b11_11_11;
    endcase
  endfunction

  reg [5:0] rgb;   // {r, g, b}
  always @* begin
    rgb = 6'b00_00_00;
    if (star) rgb = star_rgb;
    if (spray) rgb = pal(spray_idx);
    if (beam_halo) rgb = 6'b01_01_10;
    if (beam_core) rgb = 6'b11_11_11;
    if (wing && (left || !pyr)) rgb = wshade ? 6'b10_10_10 : 6'b11_11_11;
    else if (pyr) rgb = pedge ? 6'b11_11_11 : left ? 6'b01_11_11 : 6'b00_01_11;
    if (in_disc && !flood) rgb = pal(ring_idx);
    if (ray && !flood) rgb = 6'b11_11_11;
    if (flood && flood_on) rgb = pal(flood_idx);
    if (!vis) rgb = 6'b00_00_00;
  end

  // Tiny VGA Pmod: {hsync, b0, g0, r0, vsync, b1, g1, r1}
  reg [7:0] out;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) out <= 8'b1000_1000;
    else out <= {hsync, rgb[0], rgb[2], rgb[4], vsync, rgb[1], rgb[3], rgb[5]};

  assign uo_out  = out;
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;

  wire _unused = &{ena, uio_in, ui_in[7:4], 1'b0};

endmodule
