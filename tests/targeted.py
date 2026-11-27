import csv
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TRACT = ["06073100000", 100, '{"type":"Polygon","coordinates":[[[-118,32],[-117,32],[-117,33],[-118,33],[-118,32]]]}']
CRASH = ["06073", "control", 2017, -117.5, 32.5, "test", "test"]


def write(path, header, rows):
    with path.open("w", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(header)
        writer.writerows(rows)


def fixture(check, crashes, tracts, severity="warning"):
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        write(folder / "crashes.csv",
              ("county", "case_id", "accident_year", "longitude", "latitude", "jurisdiction", "city"), crashes)
        write(folder / "tracts.csv", ("geoid", "median_income", "geojson"), tracts)
        result = subprocess.run(["bash", str(ROOT / "scripts/run.sh"), tmp],
                                text=True, capture_output=True)
        assert (result.returncode != 0) == (severity == "error"), result.stderr
        with (folder / "qc_report.csv").open() as stream:
            row = next(r for r in csv.DictReader(stream) if r["check_name"] == check)
        assert row["severity"] == severity and row["flagged"] == "1", row
        assert (folder / "map_data.csv").exists() == (severity != "error")
        if severity == "error":
            kept = subprocess.check_output(
                ["psql", "-XAt", "-c", "SELECT count(*) FROM dui.crashes WHERE case_id = 'control'"],
                text=True)
            assert kept.strip() == "1", kept
        return (folder / "coordinate_failures.csv").read_text() if severity != "error" else ""


def crash(case, year=2017, lon=-117.5, lat=32.5, county="06073"):
    return [county, case, year, lon, lat, "test", "test"]


def main():
    for lon, lat, reason in [
        (None, None, "both_missing"), (None, 32, "longitude_missing"),
        (-117, None, "latitude_missing"), (0, 0, "zero_pair"),
        (-181, 32, "out_of_range_or_unparseable"), ("bad", 32, "out_of_range_or_unparseable"),
    ]:
        report = fixture("missing_or_invalid_coordinates", [CRASH, crash("bad", lon=lon, lat=lat)], [TRACT])
        assert reason in report, report
    fixture("likely_swapped_coordinates", [CRASH, crash("swap", lon=32.5, lat=-117.5)], [TRACT])
    fixture("coordinates_outside_tract_extent", [CRASH, crash("outside", lon=-120)], [TRACT])
    fixture("no_tract_match", [CRASH, crash("outside", lon=-120)], [TRACT])
    fixture("multiple_tract_matches", [CRASH], [TRACT, ["06073100100", *TRACT[1:]]])
    fixture("missing_income", [CRASH], [[TRACT[0], None, TRACT[2]]])
    fixture("excluded_outside_study_period", [CRASH, crash("late", 2022)], [TRACT], "info")
    fixture("tract_year_spikes", [CRASH, *(crash(f"spike-{n}", 2018) for n in range(10))], [TRACT])

    errors = [
        ("tract_counties_missing", [CRASH], []),
        ("collision_counties_missing", [crash("late", 2022)], [TRACT]),
        ("invalid_tract_geoid", [CRASH], [["bad", *TRACT[1:]]]),
        ("duplicate_tract_geoid", [CRASH], [TRACT, TRACT]),
        ("invalid_tract_geometry", [CRASH], [[*TRACT[:2], '{"type":"Point","coordinates":[0,0]}']]),
        ("invalid_income", [CRASH], [[TRACT[0], -1, TRACT[2]]]),
        ("invalid_collision_identity", [CRASH, crash("bad", county="00000")], [TRACT]),
        ("duplicate_collision_case_id", [CRASH, CRASH], [TRACT]),
        ("invalid_year", [CRASH, crash("bad", 1800)], [TRACT]),
    ]
    for check, crashes, tracts in errors:
        fixture(check, crashes, tracts, "error")

    # Force a reconciliation mismatch, then roll back.
    subprocess.run(["psql", "-X", "-v", "ON_ERROR_STOP=1"], text=True, check=True, input="""
BEGIN;
CREATE OR REPLACE VIEW dui.map_data AS
SELECT geoid, 2017 AS accident_year, median_income, 999::bigint AS collision_count
FROM dui.tracts;
DO $$
BEGIN
    IF (SELECT flagged FROM dui.run_qc() WHERE check_name = 'county_year_reconciliation') < 1 THEN
        RAISE EXCEPTION 'Reconciliation check did not fire';
    END IF;
END $$;
ROLLBACK;
""")
    print("Targeted PostgreSQL fixtures passed")


if __name__ == "__main__":
    main()
