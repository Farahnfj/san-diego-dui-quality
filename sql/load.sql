CREATE TEMP TABLE tract_input (geoid text, median_income integer, geojson text);
CREATE TEMP TABLE crash_input (
    county text, case_id text, accident_year integer,
    longitude text, latitude text, jurisdiction text, city text
);
\copy tract_input FROM 'tracts.csv' CSV HEADER

\if :legacy_crashes
\copy crash_input (county,case_id,accident_year,longitude,latitude) FROM 'crashes.csv' CSV HEADER
\else
\copy crash_input FROM 'crashes.csv' CSV HEADER
\endif

CREATE TEMP TABLE staged_tracts AS
SELECT geoid, median_income, ST_SetSRID(ST_GeomFromGeoJSON(geojson),4326) AS geom
FROM tract_input;

CREATE TEMP TABLE staged_crashes AS
SELECT county, case_id, accident_year,
       CASE WHEN pg_input_is_valid(longitude, 'double precision') THEN longitude::double precision
            WHEN longitude IS NOT NULL THEN 'NaN'::double precision END AS longitude,
       CASE WHEN pg_input_is_valid(latitude, 'double precision') THEN latitude::double precision
            WHEN latitude IS NOT NULL THEN 'NaN'::double precision END AS latitude,
       jurisdiction, city
FROM crash_input;

CREATE TEMP TABLE staging_qc (
    check_name text PRIMARY KEY, severity text NOT NULL, flagged bigint NOT NULL
);
INSERT INTO staging_qc VALUES
('tract_counties_missing','error', 1 - (SELECT count(DISTINCT left(geoid,5))
    FROM staged_tracts WHERE left(geoid,5) = '06073')),
('collision_counties_missing','error', 1 - (SELECT count(DISTINCT county)
    FROM staged_crashes WHERE county = '06073' AND accident_year BETWEEN 2017 AND 2021)),
('invalid_tract_geoid','error',(SELECT count(*) FROM staged_tracts WHERE geoid IS NULL OR geoid !~ '^06073[0-9]{6}$')),
('duplicate_tract_geoid','error',(SELECT count(*) FROM
    (SELECT geoid FROM staged_tracts GROUP BY geoid HAVING count(*) > 1) duplicates)),
('invalid_tract_geometry','error',(SELECT count(*) FROM staged_tracts
    WHERE geom IS NULL OR ST_IsEmpty(geom) OR NOT ST_IsValid(geom)
    OR GeometryType(geom) NOT IN ('POLYGON','MULTIPOLYGON'))),
('missing_income','warning',(SELECT count(*) FROM staged_tracts WHERE median_income IS NULL)),
('invalid_income','error',(SELECT count(*) FROM staged_tracts WHERE median_income < 0)),
('invalid_collision_identity','error',(SELECT count(*) FROM staged_crashes
    WHERE case_id IS NULL OR btrim(case_id) = '' OR county IS NULL OR county <> '06073')),
('duplicate_collision_case_id','error',(SELECT count(*) FROM
    (SELECT case_id FROM staged_crashes GROUP BY case_id HAVING count(*) > 1) duplicates)),
('invalid_year','error',(SELECT count(*) FROM staged_crashes
    WHERE accident_year IS NULL OR accident_year NOT BETWEEN 1900 AND 2100)),
('excluded_outside_study_period','info',(SELECT count(*) FROM staged_crashes
    WHERE accident_year NOT BETWEEN 2017 AND 2021));


SELECT EXISTS (SELECT FROM staging_qc WHERE severity = 'error' AND flagged > 0) AS gate_failed \gset
\if :gate_failed
\copy (SELECT * FROM staging_qc ORDER BY check_name) TO 'qc_report.csv' CSV HEADER
DO $$ BEGIN RAISE EXCEPTION 'Input quality gate failed. See qc_report.csv.'; END $$;
\endif

DELETE FROM dui.crashes;
DELETE FROM dui.tracts;
INSERT INTO dui.tracts SELECT * FROM staged_tracts;
INSERT INTO dui.crashes SELECT * FROM staged_crashes;
