#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

python3 scripts/prepare.py --collisions tests/sd.csv \
    --acs tests/acs.csv --tracts tests/tracts.geojson --out "$work"
bash scripts/run.sh "$work"
python3 - "$work" <<'PY'
import csv
from pathlib import Path
import sys

work = Path(sys.argv[1])
with (work / "qc_report.csv").open() as stream:
    report = {r["check_name"]: int(r["flagged"]) for r in csv.DictReader(stream)}
for check in ("multiple_tract_matches", "no_tract_match", "missing_or_invalid_coordinates",
              "missing_income", "excluded_outside_study_period"):
    assert report[check] == 1, (check, report)
assert report["county_year_reconciliation"] == 0
with (work / "map_data.csv").open() as stream:
    rows = list(csv.DictReader(stream))
assert len(rows) == 15
assert sum(int(row["collision_count"]) for row in rows) == 2
with (work / "collision_summary_by_year.csv").open() as stream:
    annual = list(csv.DictReader(stream))
assert sum(int(row["study_records"]) for row in annual) == 5
assert sum(int(row["assigned"]) for row in annual) == 2
PY

printf '%s\n' '06073,test-1,2017,-118.5,34.5,,' >> "$work/crashes.csv"
if bash scripts/run.sh "$work"; then
    echo "Expected duplicate case IDs to fail the gate" >&2
    exit 1
fi
test ! -e "$work/map_data.csv"
test ! -e "$work/collision_summary_by_year.csv"
tr -d '\r' < "$work/qc_report.csv" | grep -qx 'duplicate_collision_case_id,error,1'
