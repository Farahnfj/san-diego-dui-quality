import argparse
import csv
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib.ticker import StrMethodFormatter

parser = argparse.ArgumentParser(description='Plot annual collision and tract-match totals from the SQL export.')
parser.add_argument("summary", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
with args.summary.open(newline="", encoding="utf-8") as stream:
    records = list(csv.DictReader(stream))

years = [row["accident_year"] for row in records]
totals = [int(row["study_records"]) for row in records]
assigned = [int(row["assigned"]) for row in records]
unassigned = [total - matched for total, matched in zip(totals, assigned)]

fig, ax = plt.subplots(figsize=(9, 4.6), layout="constrained")
ax.bar(years, assigned, width=0.59, color="#166e79", label="Matched to one tract")
ax.bar(years, unassigned, width=0.59, bottom=assigned, color="#e8a546", label="Unassigned")
for year, total in zip(years, totals):
    ax.annotate(f"{total:,}", (year, total), xytext=(0, 7),
                textcoords="offset points", ha="center", weight="bold")
ax.set_title("Alcohol-involved crashes in San Diego County", loc="left", weight="bold")
ax.set_ylabel("Reported crashes")
ax.set_ylim(0, max(totals) * 1.23)
ax.yaxis.set_major_formatter(StrMethodFormatter("{x:,.0f}"))
ax.grid(axis="y", alpha=0.2)
ax.set_axisbelow(True)
ax.spines[["top", "right"]].set_visible(False)
ax.legend(loc="upper left", frameon=False, ncol=2)
fig.text(0.01, 0.01, "Source: SWITRS via TIMS. Labels show total records before tract assignment.", fontsize=9)
fig.get_layout_engine().set(rect=(0, .05, 1, .95))
fig.savefig(args.output, dpi=180)
