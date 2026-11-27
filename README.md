# San Diego DUI Data Quality Pipeline

A Python and PostgreSQL/PostGIS pipeline that validates reported alcohol-involved crashes in San Diego County and assigns them to census tracts. Of 8,958 crashes reported from 2017 through 2021, 8,608 matched exactly one tract (96.1%), 345 had blank coordinates, and five had valid coordinates outside the tract boundary extent. See the [example quality report](examples/qc-report.csv) and [crash map](examples/crashes-by-tract.png).

## Getting Started

### Prerequisites

- Python 3.10+ and Bash
- PostgreSQL 16+ client (`psql`)
- Docker to run PostgreSQL with PostGIS
- `openpyxl` if you use an Excel input

### Installing

1. Clone the repository.

   ```bash
   git clone https://github.com/Farahnfj/san-diego-dui-quality.git
   cd san-diego-dui-quality
   ```

2. Start a local database and set the connection variables.

   ```bash
   docker run --rm -d --name dui-postgis -p 127.0.0.1:5432:5432 \
     -e POSTGRES_DB=dui -e POSTGRES_PASSWORD=fixture-only postgis/postgis:16-3.5
   export PGHOST=127.0.0.1 PGUSER=postgres PGDATABASE=dui PGPASSWORD=fixture-only
   docker exec dui-postgis pg_isready -U postgres -d dui
   ```

3. Once the database is ready, run the pipeline on the bundled sample data and view the annual summary.

   ```bash
   python3 scripts/prepare.py --collisions tests/sd.csv --acs tests/acs.csv \
     --tracts tests/tracts.geojson --out build/demo
   bash scripts/run.sh build/demo
   cat build/demo/collision_summary_by_year.csv
   ```

For a full run, use a San Diego County alcohol-involved crash export, 2022 San Diego County census tract boundaries in GeoJSON format, and the bundled [ACS income CSV](examples/sd-acs-2022-income.csv). Keep records with blank coordinates in the export so the pipeline can count them. Get the crash data from [TIMS](https://tims.berkeley.edu/). For Excel input, install `openpyxl` with `python3 -m pip install openpyxl`.

## Running the Tests

Use a disposable database because the tests load sample data. The smoke test runs the pipeline end to end. The targeted tests check cases such as missing coordinates, duplicate crash IDs, and totals that fail to reconcile.

```bash
bash tests/smoke.sh
python3 tests/targeted.py
```

## Deployment

Use PostgreSQL 16+ with PostGIS and set the connection variables for your target database. Each successful load replaces the current project snapshot.

## Built With

- **Python** for input preparation
- **PostgreSQL** for storage and quality checks
- **PostGIS** for assigning crash locations to census tracts

## Author

[Farah Farah](https://github.com/Farahnfj)
