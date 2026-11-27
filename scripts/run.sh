#!/usr/bin/env bash
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd -- "${1:?Supply the directory containing normalized crashes.csv and tracts.csv}"
outputs=(map_data.csv collision_summary_by_year.csv coordinate_failures.csv tract_year_spikes.csv)
for output in "${outputs[@]}"; do rm -f -- "$output" "$output.pending"; done
rm -f qc_report.csv
trap 'for output in "${outputs[@]}"; do rm -f -- "$output.pending"; done' EXIT

legacy_crashes=false
case $(head -n 1 crashes.csv | tr -d '\r') in
    county,case_id,accident_year,longitude,latitude) legacy_crashes=true ;;
    county,case_id,accident_year,longitude,latitude,jurisdiction,city) ;;
    *) echo 'Unexpected crashes.csv header' >&2; exit 1 ;;
esac

psql -X -1 -v ON_ERROR_STOP=1 -v legacy_crashes="$legacy_crashes" \
    -c 'SELECT pg_advisory_xact_lock(605073, 1)' \
    -f "$repo/sql/schema.sql" -f "$repo/sql/load.sql" \
    -f "$repo/sql/quality.sql" -f "$repo/sql/annual_summary.sql" \
    -c "CREATE TEMP TABLE qc AS
        SELECT * FROM dui.run_qc()
        UNION ALL SELECT s.* FROM staging_qc s
        WHERE s.check_name NOT IN ('tract_counties_missing','collision_counties_missing',
                                   'missing_income','excluded_outside_study_period')" \
    -c "\copy (SELECT * FROM qc ORDER BY check_name) TO 'qc_report.csv' CSV HEADER" \
    -c "DO \$\$ BEGIN IF EXISTS (SELECT FROM qc WHERE severity = 'error' AND flagged > 0)
        THEN RAISE EXCEPTION 'Quality gate failed. See qc_report.csv.'; END IF; END \$\$;" \
    -c "\copy (SELECT * FROM dui.annual_summary ORDER BY accident_year) TO 'collision_summary_by_year.csv.pending' CSV HEADER" \
    -c "\copy (SELECT * FROM dui.map_data ORDER BY geoid,accident_year) TO 'map_data.csv.pending' CSV HEADER" \
    -c "\copy (SELECT * FROM dui.coordinate_failures ORDER BY accident_year,jurisdiction,city,coordinate_failure) TO 'coordinate_failures.csv.pending' CSV HEADER" \
    -c "\copy (SELECT * FROM dui.tract_year_spikes ORDER BY geoid,accident_year) TO 'tract_year_spikes.csv.pending' CSV HEADER"
for output in "${outputs[@]}"; do mv -- "$output.pending" "$output"; done
