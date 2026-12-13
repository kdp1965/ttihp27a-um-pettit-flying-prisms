# Frames of the design as a monitor would show them, under Verilator.
#   make            build the simulator
#   make demo       out/demo.gif: seconds 35 to 40 after reset, untouched (two pulses split, one flash)
#   make sheet      out/sheet.png: a contact sheet of the same flash
#   make check      a simulated minute: every spectrum fan starts at a prism
PY ?= ../../.venv/bin/python
SRC = ../../src/project.v
TOP = tt_um_pettit_flying_prisms
BIN = obj_dir/V$(TOP)

$(BIN): $(SRC) render.cpp
	verilator --cc --exe --build -j 0 -O3 -Wall -Wno-fatal --top-module $(TOP) $(SRC) render.cpp > build.log 2>&1 || (cat build.log; false)
	@grep -c '%Warning' build.log || true

out:
	mkdir -p out

demo: $(BIN) out
	$(BIN) out/demo.raw 2400 2100 2
	$(PY) raw2img.py out/demo.raw out/demo.gif

sheet: $(BIN) out
	$(BIN) out/sheet.raw 2265 2177 8
	$(PY) raw2img.py out/sheet.raw out/sheet.png --scale 0.5

clean:
	rm -rf obj_dir out build.log

# A simulated minute without flashes: every spectrum fan must start at a prism.
check: $(BIN) out
	$(BIN) out/check.raw 3600 0 1 0:4
	$(PY) check_hits.py out/check.raw
	rm out/check.raw
