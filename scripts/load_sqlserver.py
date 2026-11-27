import argparse
import csv
import json
import math
import os
from pathlib import Path

import pyodbc
from shapely.geometry import shape


def rows(path):
    with path.open(newline="", encoding="utf-8-sig") as stream:
        yield from csv.DictReader(stream)


def coordinate(raw):
    if not raw:
        return None, False
    try:
        value = float(raw)
    except ValueError:
        return None, True
    return (value, False) if math.isfinite(value) else (None, True)


def main():
    parser = argparse.ArgumentParser(description='Load normalized CSVs into the standalone SQL Server or Azure SQL schema.')
    parser.add_argument("input_dir", type=Path)
    args = parser.parse_args()

    tracts = []
    for row in rows(args.input_dir / "tracts.csv"):
        geometry = shape(json.loads(row["geojson"]))
        if geometry.is_empty or not geometry.is_valid or geometry.geom_type not in {"Polygon", "MultiPolygon"}:
            raise ValueError(f"Invalid tract geometry for {row['geoid']}")
        income = int(row["median_income"]) if row["median_income"] else None
        tracts.append((row["geoid"], income, geometry.wkt, *geometry.bounds))
    crashes = []
    for row in rows(args.input_dir / "crashes.csv"):
        lon, bad_lon = coordinate(row["longitude"])
        lat, bad_lat = coordinate(row["latitude"])
        crashes.append((row["county"], row["case_id"], int(row["accident_year"]),
                        lon, lat, bad_lon, bad_lat, row.get("jurisdiction") or None,
                        row.get("city") or None))

    connection = pyodbc.connect(os.environ["DUI_SQLSERVER_CONNECTION"], autocommit=False)
    try:
        cursor = connection.cursor()
        cursor.execute("""
            IF @@TRANCOUNT = 0 BEGIN TRANSACTION;
            DECLARE @lock_result int;
            EXEC @lock_result = sys.sp_getapplock @Resource=N'dui.snapshot',
                @LockMode='Exclusive', @LockOwner='Transaction', @LockTimeout=60000;
            IF @lock_result < 0 THROW 50001, 'Could not lock DUI snapshot', 1;
        """)
        cursor.execute("DELETE FROM dui.crashes; DELETE FROM dui.tracts;")
        if tracts:
            cursor.executemany("""
                INSERT INTO dui.tracts
                    (geoid,median_income,geom,min_lon,min_lat,max_lon,max_lat)
                VALUES (?, ?, geometry::STGeomFromText(CONVERT(nvarchar(max), ?),4326), ?, ?, ?, ?)
            """, tracts)
        if crashes:
            cursor.executemany("""
                INSERT INTO dui.crashes
                    (county,case_id,accident_year,longitude,latitude,longitude_malformed,
                     latitude_malformed,jurisdiction,city)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, crashes)
        findings = cursor.execute("EXEC dui.run_qc;").fetchall()
        for finding in sorted(findings, key=lambda row: row.check_name):
            print(f"{finding.check_name},{finding.severity},{finding.flagged}")
        if any(row.severity == "error" and row.flagged for row in findings):
            raise RuntimeError("SQL Server QC gate failed")
        connection.commit()
    except Exception:
        connection.rollback()
        raise
    finally:
        connection.close()


if __name__ == "__main__":
    main()
