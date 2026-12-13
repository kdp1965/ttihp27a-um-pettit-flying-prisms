# SPDX-FileCopyrightText: © 2026 Ken Pettit
# SPDX-License-Identifier: Apache-2.0
#
# The VGA frame: 800 clocks a line with a 96-clock sync pulse, 525 lines a frame with a 2-line pulse,
# black outside the 640 x 480 picture, something in it. The picture itself is looked at with test/render.

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge
from cocotb.utils import get_sim_time

CLK_NS = 40


async def reset(dut):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1


@cocotb.test()
async def test_sync(dut):
    await reset(dut)
    assert dut.uio_oe.value == 0

    await FallingEdge(dut.hsync)
    t0 = get_sim_time("ns")
    await RisingEdge(dut.hsync)
    t1 = get_sim_time("ns")
    await FallingEdge(dut.hsync)
    t2 = get_sim_time("ns")
    assert (t1 - t0) == 96 * CLK_NS, f"hsync pulse {(t1 - t0) / CLK_NS} clocks"
    assert (t2 - t0) == 800 * CLK_NS, f"line {(t2 - t0) / CLK_NS} clocks"

    await FallingEdge(dut.vsync)
    t0 = get_sim_time("ns")
    await RisingEdge(dut.vsync)
    t1 = get_sim_time("ns")
    await FallingEdge(dut.vsync)
    t2 = get_sim_time("ns")
    assert (t1 - t0) == 2 * 800 * CLK_NS, f"vsync pulse {(t1 - t0) / (800 * CLK_NS)} lines"
    assert (t2 - t0) == 525 * 800 * CLK_NS, f"frame {(t2 - t0) / (800 * CLK_NS)} lines"
    dut._log.info("line 800 clocks, frame 525 lines")


@cocotb.test()
async def test_picture(dut):
    """One frame with a pulse fired: prisms and light inside the picture, black outside it."""
    await reset(dut)
    dut.ui_in.value = 0b0101          # fire pulses, no random flash
    await RisingEdge(dut.vsync)
    await RisingEdge(dut.vsync)       # the frame counter has moved, a pulse is on its way
    for _ in range(2):
        await RisingEdge(dut.hsync)   # line 493 starts 48 clocks after this edge
    x, y, lit, outside, colours = -47, -31, 0, 0, set()
    prev = 1
    while y < 480:
        await RisingEdge(dut.clk)
        o = int(dut.uo_out.value)
        hs, rgb = o >> 7, o & 0x77
        if rgb:
            if 0 <= x < 640 and 0 <= y < 480:
                lit += 1
                colours.add(rgb)
            else:
                outside += 1
        x += 1
        if hs and not prev:
            x, y = -47, y + 1
        prev = hs
    dut._log.info(f"{lit} lit pixels, {len(colours)} colours, {outside} outside the picture")
    assert outside == 0
    assert lit > 2000 and len(colours) >= 4
