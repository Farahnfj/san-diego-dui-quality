import argparse
import csv
import json
from collections import Counter
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib.patches import Patch, PathPatch
from matplotlib.path import Path as PlotPath
from matplotlib.ticker import FuncFormatter

BINS = (
    (0, "0", "#f1f3f4"),
    (4, "1–4", "#d4edf0"),
    (9, "5–9", "#99ced3"),
    (19, "10–19", "#55a7af"),
    (39, "20–39", "#207884"),
    (float("inf"), "40+", "#113e55"),
)

parser = argparse.ArgumentParser(description='Map reported alcohol-involved crash counts from the tract-year SQL export.')
parser.add_argument("map_data", type=Path)
parser.add_argument("tracts", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()

counts = Counter()
keys = set()
with args.map_data.open(newline="", encoding="utf-8") as stream:
    for row in csv.DictReader(stream):
        key = (row["geoid"], int(row["accident_year"]))
        count = int(row["collision_count"])
        if key in keys or count < 0:
            raise ValueError(f"Duplicate tract-year or negative count at {key}")
        keys.add(key)
        counts[key[0]] += count

features = json.loads(args.tracts.read_text(encoding="utf-8"))["features"]
shapes = {feature["properties"]["GEOID"]: feature["geometry"] for feature in features}
expected = {(geoid, year) for geoid in shapes for year in range(2017, 2022)}
if len(shapes) != len(features) or keys != expected:
    raise ValueError("Expected one row per boundary GEOID and study year, 2017–2021")


def draw(ax):
    for geoid, shape in shapes.items():
        color = next(color for maximum, _, color in BINS if counts[geoid] <= maximum)
        polygons = [shape["coordinates"]] if shape["type"] == "Polygon" else shape["coordinates"]
        for polygon in polygons:
            paths = [PlotPath(ring, closed=True) for ring in polygon]
            ax.add_patch(PathPatch(PlotPath.make_compound_path(*paths),
                                   facecolor=color, edgecolor="#fff", linewidth=0.28))
    ax.autoscale_view()
    ax.set_aspect(1.0 / 0.8387)
    ax.xaxis.set_major_formatter(FuncFormatter(lambda x, _: f"{abs(x):g}°W"))
    ax.yaxis.set_major_formatter(FuncFormatter(lambda y, _: f"{y:g}°N"))
    ax.tick_params(labelsize=8, length=2)


fig, (county, inset) = plt.subplots(1, 2, figsize=(11.5, 6), layout="constrained")
draw(county)
draw(inset)
county.set_title("Countywide", loc="left", weight="bold")
inset.set_title("San Diego and nearby communities", loc="left", weight="bold")
inset.set_xlim(-117.34, -116.93)
inset.set_ylim(32.53, 32.99)
fig.suptitle("Alcohol-involved crashes by census tract", fontsize=19, weight="bold")
county.legend(handles=[Patch(facecolor=color, label=label) for _, label, color in BINS],
              title="2017–2021 count", loc="upper right", fontsize=8)
fig.get_layout_engine().set(rect=(0, .07, 1, .93))
fig.text(.04, .04, f"San Diego County  •  {sum(counts.values()):,} reported crashes assigned to {len(counts):,} tract records",
         fontsize=9, color="#334155")
fig.text(.04, .015, "Sources: SWITRS via TIMS and 2022 Census TIGER/Line. Shading shows counts within tract boundaries.",
         fontsize=8, color="#475569")
fig.savefig(args.output, dpi=180)
