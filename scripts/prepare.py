import argparse
import csv
import json
import re
from pathlib import Path

COUNTY = "06073"
COLLISION_FIELDS = ("CASE_ID", "ACCIDENT_YEAR", "POINT_X", "POINT_Y")


def csv_rows(path, required):
    with path.open(newline="", encoding="utf-8-sig") as stream:
        reader = csv.DictReader(stream)
        if not reader.fieldnames or not set(required).issubset(reader.fieldnames):
            raise ValueError(f"{path.name} must include {', '.join(required)}")
        yield from reader


def collision_rows(path):
    if path.suffix.lower() == ".xlsx":
        from openpyxl import load_workbook

        workbook = load_workbook(path, read_only=True, data_only=True)
        try:
            rows = iter(workbook.active.values)
            header = next(rows, ())
            if not set(COLLISION_FIELDS).issubset(header):
                raise ValueError(f"{path.name} must include {', '.join(COLLISION_FIELDS)}")
            for row in rows:
                if any(value is not None for value in row):
                    yield dict(zip(header, row))
        finally:
            workbook.close()
    else:
        yield from csv_rows(path, COLLISION_FIELDS)


def clean(value):
    if value is None:
        return ""
    if isinstance(value, float) and value.is_integer():
        return str(int(value))
    return str(value).strip()


def normalize_collisions(path):
    for row in collision_rows(path):
        county_name = clean(row.get("COUNTY")).upper()
        if county_name and county_name not in {"SAN DIEGO", COUNTY, "073", "73"}:
            raise ValueError("Expected TIMS collisions for San Diego County")
        if "ALCOHOL_INVOLVED" in row and clean(row["ALCOHOL_INVOLVED"]).upper() != "Y":
            continue
        yield (COUNTY, *(clean(row.get(field)) for field in COLLISION_FIELDS),
               clean(row.get("JURIS")), clean(row.get("CITY")))


def write(path, header, records):
    with path.open("w", newline="", encoding="utf-8") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(header)
        writer.writerows(records)


def main():
    parser = argparse.ArgumentParser(description='Normalize San Diego TIMS collisions, ACS income and 2022 tract geometry.')
    for name in ("collisions", "acs", "tracts", "out"):
        parser.add_argument(f"--{name}", required=True, type=Path)
    args = parser.parse_args()

    income = {}
    for row in csv_rows(args.acs, ("geoid", "median_income")):
        key = row["geoid"].strip()
        if not re.fullmatch(r"06073[0-9]{6}", key):
            raise ValueError(f"Invalid San Diego ACS GEOID: {key}")
        if key in income:
            raise ValueError(f"Duplicate ACS tract GEOID: {key}")
        estimate = row["median_income"].strip()
        income[key] = "" if estimate == "-666666666" else estimate

    features = json.loads(args.tracts.read_text())["features"]
    tract_rows = []
    for feature in features:
        key = str(feature["properties"]["GEOID"])
        if key.startswith(COUNTY):
            geometry = feature["geometry"]
            tract_rows.append((key, income.get(key, ""), json.dumps(geometry) if geometry else ""))
    unmatched = sorted(set(income) - {row[0] for row in tract_rows})
    if unmatched:
        raise ValueError(f"{len(unmatched)} ACS GEOIDs absent from tract boundaries (first: {unmatched[0]})")

    crashes = list(normalize_collisions(args.collisions))
    args.out.mkdir(parents=True, exist_ok=True)
    write(args.out / "tracts.csv", ("geoid", "median_income", "geojson"), tract_rows)
    write(args.out / "crashes.csv", ("county", "case_id", "accident_year", "longitude", "latitude", "jurisdiction", "city"), crashes)


if __name__ == "__main__":
    main()
