IF SCHEMA_ID('dui') IS NULL EXEC ('CREATE SCHEMA dui');
GO
IF OBJECT_ID('dui.tracts', 'U') IS NULL
CREATE TABLE dui.tracts (
    geoid varchar(11) COLLATE Latin1_General_100_BIN2 NOT NULL PRIMARY KEY
        CHECK (LEN(geoid) = 11 AND geoid LIKE '06073%' AND geoid NOT LIKE '%[^0-9]%'),
    median_income int NULL CHECK (median_income >= 0),
    geom geometry NOT NULL CHECK (geom.STSrid = 4326 AND geom.STIsValid() = 1
        AND geom.STIsEmpty() = 0 AND geom.STGeometryType() IN ('Polygon','MultiPolygon')),
    min_lon float NOT NULL, min_lat float NOT NULL,
    max_lon float NOT NULL, max_lat float NOT NULL,
    CHECK (min_lon <= max_lon AND min_lat <= max_lat)
);
IF OBJECT_ID('dui.crashes', 'U') IS NULL
CREATE TABLE dui.crashes (
    county varchar(5) NOT NULL CHECK (county = '06073'),
    case_id nvarchar(100) COLLATE Latin1_General_100_BIN2 NOT NULL PRIMARY KEY
        CHECK (LEN(LTRIM(RTRIM(case_id))) > 0),
    accident_year int NOT NULL CHECK (accident_year BETWEEN 1900 AND 2100),
    longitude float NULL, latitude float NULL,
    longitude_malformed bit NOT NULL, latitude_malformed bit NOT NULL,
    jurisdiction nvarchar(100) NULL, city nvarchar(150) NULL
);
GO
CREATE OR ALTER VIEW dui.coordinate_diagnostics AS
WITH bounds AS (
    SELECT MIN(min_lon) AS west, MAX(max_lon) AS east,
           MIN(min_lat) AS south, MAX(max_lat) AS north
    FROM dui.tracts
)
SELECT c.*,
       CASE WHEN longitude IS NULL AND latitude IS NULL
                AND longitude_malformed = 0 AND latitude_malformed = 0 THEN 'both_missing'
            WHEN longitude IS NULL AND longitude_malformed = 0 THEN 'longitude_missing'
            WHEN latitude IS NULL AND latitude_malformed = 0 THEN 'latitude_missing'
            WHEN longitude = 0 AND latitude = 0 THEN 'zero_pair'
            WHEN longitude_malformed = 1 OR latitude_malformed = 1
                OR longitude NOT BETWEEN -180 AND 180 OR latitude NOT BETWEEN -90 AND 90
                THEN 'out_of_range_or_unparseable' END AS coordinate_failure,
       CASE WHEN latitude BETWEEN west AND east AND longitude BETWEEN south AND north
            THEN 1 ELSE 0 END AS likely_swapped,
       CASE WHEN longitude BETWEEN -180 AND 180 AND latitude BETWEEN -90 AND 90
            AND NOT (longitude = 0 AND latitude = 0)
            AND NOT (longitude BETWEEN west AND east AND latitude BETWEEN south AND north)
            THEN 1 ELSE 0 END AS outside_tract_extent
FROM dui.crashes c CROSS JOIN bounds
WHERE accident_year BETWEEN 2017 AND 2021;
GO
CREATE OR ALTER VIEW dui.assignments AS
SELECT c.county, c.case_id, c.accident_year,
       CASE WHEN m.total = 1 THEN m.geoid END AS geoid,
       CASE WHEN c.coordinate_failure IS NOT NULL THEN 'missing_or_invalid_coordinates'
            WHEN m.total = 0 THEN 'no_tract_match'
            WHEN m.total > 1 THEN 'multiple_tract_matches'
            ELSE 'assigned' END AS status
FROM dui.coordinate_diagnostics c
CROSS APPLY (VALUES (CASE WHEN c.coordinate_failure IS NULL
    THEN geometry::Point(c.longitude, c.latitude, 4326) END)) p(pt)
CROSS APPLY (
    SELECT COUNT_BIG(*) AS total, MIN(t.geoid) AS geoid
    FROM dui.tracts t
    WHERE c.longitude BETWEEN t.min_lon AND t.max_lon
      AND c.latitude BETWEEN t.min_lat AND t.max_lat
      AND t.geom.STIntersects(p.pt) = 1
) m;
GO
CREATE OR ALTER VIEW dui.map_data AS
SELECT t.geoid, y.accident_year, t.median_income, COALESCE(a.total, 0) AS collision_count
FROM dui.tracts t CROSS JOIN (VALUES (2017),(2018),(2019),(2020),(2021)) y(accident_year)
LEFT JOIN (
    SELECT geoid, accident_year, COUNT_BIG(*) AS total
    FROM dui.assignments WHERE status = 'assigned' GROUP BY geoid, accident_year
) a ON a.geoid = t.geoid AND a.accident_year = y.accident_year;
GO
CREATE OR ALTER VIEW dui.annual_summary AS
SELECT accident_year, COUNT_BIG(*) AS study_records,
       COUNT_BIG(CASE WHEN status = 'assigned' THEN 1 END) AS assigned,
       COUNT_BIG(CASE WHEN status = 'missing_or_invalid_coordinates' THEN 1 END) AS missing_or_invalid_coordinates,
       COUNT_BIG(CASE WHEN status = 'no_tract_match' THEN 1 END) AS no_tract_match,
       COUNT_BIG(CASE WHEN status = 'multiple_tract_matches' THEN 1 END) AS multiple_tract_matches
FROM dui.assignments GROUP BY accident_year;
GO
CREATE OR ALTER VIEW dui.coordinate_failures AS
SELECT accident_year, jurisdiction, city, coordinate_failure, COUNT_BIG(*) AS failures
FROM dui.coordinate_diagnostics WHERE coordinate_failure IS NOT NULL
GROUP BY accident_year, jurisdiction, city, coordinate_failure;
GO
CREATE OR ALTER VIEW dui.tract_year_spikes AS
WITH counts AS (
    SELECT geoid, accident_year, collision_count,
           LAG(collision_count) OVER (PARTITION BY geoid ORDER BY accident_year) AS prior_count
    FROM dui.map_data
)
SELECT * FROM counts
WHERE collision_count >= 10 AND collision_count - prior_count >= 5
  AND collision_count >= 2 * prior_count;
GO
CREATE OR ALTER PROCEDURE dui.run_qc
AS
BEGIN
    SET NOCOUNT ON;
    WITH inputs AS (
        SELECT accident_year, COUNT_BIG(*) AS total FROM dui.crashes
        WHERE accident_year BETWEEN 2017 AND 2021 GROUP BY accident_year
    ), mapped AS (
        SELECT accident_year, SUM(collision_count) AS total FROM dui.map_data GROUP BY accident_year
    )
    SELECT 'tract_counties_missing' AS check_name, 'error' AS severity,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dui.tracts) THEN 0 ELSE 1 END AS bigint) AS flagged
    UNION ALL SELECT 'collision_counties_missing','error',CASE WHEN EXISTS (SELECT 1 FROM inputs) THEN 0 ELSE 1 END
    UNION ALL SELECT 'missing_income','warning',COUNT_BIG(*) FROM dui.tracts WHERE median_income IS NULL
    UNION ALL SELECT 'excluded_outside_study_period','info',COUNT_BIG(*) FROM dui.crashes
        WHERE accident_year NOT BETWEEN 2017 AND 2021
    UNION ALL SELECT labels.status,'warning',COUNT_BIG(a.status)
        FROM (VALUES ('missing_or_invalid_coordinates'), ('no_tract_match'), ('multiple_tract_matches')) labels(status)
        LEFT JOIN dui.assignments a ON a.status = labels.status GROUP BY labels.status
    UNION ALL SELECT 'likely_swapped_coordinates','warning',COUNT_BIG(*) FROM dui.coordinate_diagnostics WHERE likely_swapped = 1
    UNION ALL SELECT 'coordinates_outside_tract_extent','warning',COUNT_BIG(*) FROM dui.coordinate_diagnostics WHERE outside_tract_extent = 1
    UNION ALL SELECT 'tract_year_spikes','warning',COUNT_BIG(*) FROM dui.tract_year_spikes
    UNION ALL SELECT 'county_year_reconciliation','error',COUNT_BIG(*)
        FROM inputs i FULL JOIN dui.annual_summary a ON a.accident_year = i.accident_year
        FULL JOIN mapped m ON m.accident_year = COALESCE(i.accident_year, a.accident_year)
        WHERE COALESCE(i.total,0) <> COALESCE(a.study_records,0)
           OR COALESCE(a.assigned,0) <> COALESCE(m.total,0);
END;
GO
