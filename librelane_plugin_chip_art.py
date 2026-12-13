"""LibreLane plugin: the chip art step of this project.

LibreLane imports every module named librelane_plugin_* that it finds on the
Python path, and `python -m librelane` (what tt_tool.py --harden runs, locally
and in the GitHub action) is started from the repository root, so this file is
picked up without any change to the flow.  Where the step runs is decided in
src/config.json (meta.substituting_steps), not here.
"""
import json
import os
import re
from typing import List, Optional

from librelane.config import Variable
from librelane.common import Path
from librelane.state import DesignFormat
from librelane.steps import Step
from librelane.steps.odb import OdbpyStep

HERE = os.path.dirname(os.path.abspath(__file__))

GDS_LAYER = {"Metal1": (8, 0), "Metal2": (10, 0), "Metal3": (30, 0), "Metal4": (50, 0)}   # drawing layers
KEEPOUT_GROW = 0.6  # um: the Metal4 wide-metal spacing, kept between the picture and any wire or cell


def merge_art(gds_in, gds_out, art_gds, cell_name, origin):
    """Copies a GDS view and places the art cell in its top cell at the die
    coordinates `origin` (um).  Returns the number of metal shapes added."""
    import klayout.db as kdb
    layout = kdb.Layout()
    layout.read(str(gds_in))
    top = layout.top_cell()               # taken before the art cell exists: until it is placed it is a second top
    art_layout = kdb.Layout()
    art_layout.read(str(art_gds))
    source = art_layout.cell(cell_name)
    if source is None:
        raise ValueError(f"cell {cell_name} not in {art_gds}")
    target = layout.create_cell(cell_name)
    target.copy_tree(source)
    x, y = (int(round(v / layout.dbu)) for v in origin)
    top.insert(kdb.CellInstArray(target.cell_index(), kdb.Trans(kdb.Vector(x, y))))
    layout.write(str(gds_out))
    return sum(target.shapes(layout.layer(*GDS_LAYER[name])).size() for name in GDS_LAYER)


def patch_lef(lef_in, lef_out, design, box, layers):
    """Adds the art's box to the tile LEF as an obstruction on every layer the
    picture is drawn on, so that the Tiny Tapeout top-level router stays off it."""
    lines = open(lef_in).read().split("\n")
    rect = []
    for layer in layers:
        rect += [
            f"      LAYER {layer} ;",
            f"        RECT {box[0]:.3f} {box[1]:.3f} {box[2]:.3f} {box[3]:.3f} ;",
        ]
    obs = next((i for i, line in enumerate(lines) if re.match(r"^\s*OBS\s*$", line)), None)
    if obs is not None:
        end = next(i for i in range(obs + 1, len(lines)) if re.match(r"^\s*END\s*$", lines[i]))
        lines[end:end] = rect
    else:
        end = next(i for i, line in enumerate(lines) if re.match(rf"^END\s+{re.escape(design)}\s*$", line))
        lines[end:end] = ["  OBS"] + rect + ["  END"]
    with open(lef_out, "w") as f:
        f.write("\n".join(lines))


@Step.factory.register()
class ChipArt(Step):
    """Merges a metal-only art cell (tools/chip_art.py: a bitmap on a 0.6 um
    pixel grid that meets the metal rules by construction, drawn on the
    layers listed in art.json) into every GDS view after stream-out, and adds
    its box to the tile LEF as an obstruction on each of those layers.

    The art is floating metal and exists only in the GDS: not in the ODB, the
    DEF or the netlist, so LVS has nothing to see.  The tile's own router is
    kept off the box by a ROUTING_OBSTRUCTIONS entry in src/config.json (the
    "routing_obstruction" of art.json).  With Metal4 alone, the standard cells
    and the Metal1 to Metal3 wiring under the picture stay where they are; on
    the lower layers it needs Project.ArtKeepout to empty the box first.

    Inserted with "+Magic.WriteLEF": "Project.ChipArt", which is before the
    DRC steps: they check the art in place."""

    id = "Project.ChipArt"
    name = "Chip Art into the GDS and the LEF"
    inputs = [DesignFormat.GDS, DesignFormat.LEF]
    outputs = [DesignFormat.GDS, DesignFormat.KLAYOUT_GDS, DesignFormat.MAG_GDS, DesignFormat.LEF]

    config_vars = [
        Variable(
            "CHIP_ART_JSON",
            Optional[Path],
            "The art.json written by tools/chip_art.py: the art GDS (relative to the json), its cell, its die origin and its box. Unset: no art.",
            default=None,
        ),
        Variable(
            "CHIP_ART_CUT_ROWS",
            bool,
            "Project.ArtKeepout cuts the standard-cell rows under the art's box (no cells, filler or Metal1 rails there). Pair it with ROUTING_OBSTRUCTIONS on Metal2 to Metal4 over the box.",
            default=False,
        ),
    ]

    def run(self, state_in, **kwargs):
        if self.config["CHIP_ART_JSON"] is None:
            return {}, {}
        art_json = str(self.config["CHIP_ART_JSON"])
        info = json.load(open(art_json))
        art_gds = os.path.join(os.path.dirname(os.path.abspath(art_json)), info["gds"])
        design = self.config["DESIGN_NAME"]
        views = {}
        done = []
        for fmt in (DesignFormat.GDS, DesignFormat.KLAYOUT_GDS, DesignFormat.MAG_GDS):
            source = state_in.get(fmt.id)     # State.get takes the format's id, not the DesignFormat
            if source is None:
                continue
            out = os.path.join(self.step_dir, f"{design}.{fmt.extension}")
            count = merge_art(source, out, art_gds, info["cell"], info["origin"])
            views[fmt] = Path(out)
            done.append(f"{fmt.extension}: {count} shapes")
        lef = state_in.get(DesignFormat.LEF.id)
        if lef is not None:
            out = os.path.join(self.step_dir, f"{design}.lef")
            patch_lef(lef, out, design, info["box"], info.get("layers", ["Metal4"]))
            views[DesignFormat.LEF] = Path(out)
            done.append("lef: OBS added on " + " ".join(info.get("layers", ["Metal4"])))
        with open(os.path.join(self.step_dir, "chip_art.log"), "w") as f:
            f.write(f"{info['cell']} at {info['origin']}, box {info['box']}: {'; '.join(done)}\n")
        return views, {}


@Step.factory.register()
class ArtKeepout(OdbpyStep):
    """Cuts the standard-cell rows under the chip art's box (CHIP_ART_JSON,
    with CHIP_ART_CUT_ROWS) right after OpenROAD.CutRows and before the PDN:
    nothing is ever placed there (filler included) and no Metal1 rails are
    drawn there, so the picture lies on bare oxide and can be drawn on Metal1 too.
    "+OpenROAD.CutRows": "Project.ArtKeepout"."""

    id = "Project.ArtKeepout"
    name = "Chip Art Keep-out (cut rows)"
    config_vars = ChipArt.config_vars

    def get_script_path(self):
        return os.path.join(HERE, "tools", "odb_art_keepout.py")

    def get_command(self) -> List[str]:
        # The rows are cut under the box grown by the same 0.6 um as the routing obstructions in
        # src/config.json. Cut under the bare box, the first cell right of the picture has its pins
        # under the grown Metal2 obstruction, and the router reports every via on them as a short.
        x0, y0, x1, y1 = json.load(open(str(self.config["CHIP_ART_JSON"])))["box"]
        grown = [x0 - KEEPOUT_GROW, y0 - KEEPOUT_GROW, x1 + KEEPOUT_GROW, y1 + KEEPOUT_GROW]
        return super().get_command() + ["--box"] + [f"{v:.3f}" for v in grown]

    def run(self, state_in, **kwargs):
        if self.config["CHIP_ART_JSON"] is None or not self.config["CHIP_ART_CUT_ROWS"]:
            return {}, {}
        return super().run(state_in, **kwargs)
