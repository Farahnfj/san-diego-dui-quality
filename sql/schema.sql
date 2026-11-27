CREATE EXTENSION IF NOT EXISTS postgis;
CREATE SCHEMA IF NOT EXISTS dui;

CREATE TABLE IF NOT EXISTS dui.tracts (
    geoid text PRIMARY KEY CHECK (geoid ~ '^06073[0-9]{6}$'),
    median_income integer CHECK (median_income >= 0),
    geom geometry(Geometry, 4326) NOT NULL CHECK (
        NOT ST_IsEmpty(geom) AND ST_IsValid(geom)
        AND GeometryType(geom) IN ('POLYGON', 'MULTIPOLYGON')
    )
);
CREATE INDEX IF NOT EXISTS dui_tracts_geom ON dui.tracts USING gist (geom);

CREATE TABLE IF NOT EXISTS dui.crashes (
    county text NOT NULL CHECK (county = '06073'),
    case_id text PRIMARY KEY CHECK (btrim(case_id) <> ''),
    accident_year integer NOT NULL CHECK (accident_year BETWEEN 1900 AND 2100),
    longitude double precision,
    latitude double precision,
    jurisdiction text,
    city text
);
CREATE INDEX IF NOT EXISTS dui_crashes_year ON dui.crashes (accident_year);
