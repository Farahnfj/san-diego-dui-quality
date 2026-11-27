CREATE OR REPLACE VIEW dui.coordinate_diagnostics AS
WITH bounds AS (
    SELECT ST_Extent(geom) AS box FROM dui.tracts
)
SELECT c.*,
       CASE
           WHEN longitude IS NULL AND latitude IS NULL THEN 'both_missing'
           WHEN longitude IS NULL THEN 'longitude_missing'
           WHEN latitude IS NULL THEN 'latitude_missing'
           WHEN longitude = 0 AND latitude = 0 THEN 'zero_pair'
           WHEN NOT (longitude BETWEEN -180 AND 180 AND latitude BETWEEN -90 AND 90)
               THEN 'out_of_range_or_unparseable'
       END AS coordinate_failure,
       coalesce(
           latitude BETWEEN ST_XMin(box) AND ST_XMax(box)
           AND longitude BETWEEN ST_YMin(box) AND ST_YMax(box), false
       ) AS likely_swapped,
       coalesce(
           longitude BETWEEN -180 AND 180 AND latitude BETWEEN -90 AND 90
           AND NOT (longitude = 0 AND latitude = 0)
           AND NOT (longitude BETWEEN ST_XMin(box) AND ST_XMax(box)
                    AND latitude BETWEEN ST_YMin(box) AND ST_YMax(box)), false
       ) AS outside_tract_extent
FROM dui.crashes c CROSS JOIN bounds
WHERE accident_year BETWEEN 2017 AND 2021;

CREATE OR REPLACE VIEW dui.assignments AS
SELECT c.county, c.case_id, c.accident_year,
       CASE WHEN match.total = 1 THEN match.geoid END AS geoid,
       CASE WHEN c.coordinate_failure IS NOT NULL THEN 'missing_or_invalid_coordinates'
            WHEN match.total = 0 THEN 'no_tract_match'
            WHEN match.total > 1 THEN 'multiple_tract_matches'
            ELSE 'assigned' END AS status
FROM dui.coordinate_diagnostics c
CROSS JOIN LATERAL (
    SELECT CASE WHEN c.coordinate_failure IS NULL
                THEN ST_SetSRID(ST_MakePoint(c.longitude,c.latitude),4326) END AS point
) p
CROSS JOIN LATERAL (
    SELECT count(*) AS total, min(t.geoid) AS geoid
    FROM dui.tracts t
    WHERE t.geom && p.point AND ST_Covers(t.geom,p.point)
) match;

CREATE OR REPLACE VIEW dui.map_data AS
SELECT t.geoid, y.accident_year, t.median_income, coalesce(a.total,0) AS collision_count
FROM dui.tracts t CROSS JOIN generate_series(2017,2021) y(accident_year)
LEFT JOIN (
    SELECT geoid, accident_year, count(*) AS total
    FROM dui.assignments WHERE status = 'assigned' GROUP BY geoid, accident_year
) a USING (geoid, accident_year);

CREATE OR REPLACE VIEW dui.coordinate_failures AS
SELECT accident_year, jurisdiction, city, coordinate_failure, count(*) AS failures
FROM dui.coordinate_diagnostics WHERE coordinate_failure IS NOT NULL
GROUP BY accident_year, jurisdiction, city, coordinate_failure;

CREATE OR REPLACE VIEW dui.tract_year_spikes AS
WITH counts AS (
    SELECT geoid, accident_year, collision_count,
           lag(collision_count) OVER (PARTITION BY geoid ORDER BY accident_year) AS prior_count
    FROM dui.map_data
)
SELECT * FROM counts
WHERE collision_count >= 10 AND collision_count - prior_count >= 5
  AND collision_count >= 2 * prior_count;

CREATE OR REPLACE FUNCTION dui.run_qc()
RETURNS TABLE (check_name text, severity text, flagged bigint)
LANGUAGE sql STABLE AS $$
WITH inputs AS (
    SELECT accident_year, count(*) AS total FROM dui.crashes
    WHERE accident_year BETWEEN 2017 AND 2021 GROUP BY accident_year
), outcomes AS (
    SELECT accident_year, count(*) AS total,
           count(*) FILTER (WHERE status = 'assigned') AS assigned
    FROM dui.assignments GROUP BY accident_year
), mapped AS (
    SELECT accident_year, sum(collision_count) AS total FROM dui.map_data GROUP BY accident_year
)
SELECT 'tract_counties_missing','error',(NOT EXISTS (SELECT FROM dui.tracts))::int::bigint
UNION ALL SELECT 'collision_counties_missing','error',(NOT EXISTS (SELECT FROM inputs))::int::bigint
UNION ALL SELECT 'missing_income','warning',count(*) FROM dui.tracts WHERE median_income IS NULL
UNION ALL SELECT 'excluded_outside_study_period','info',count(*) FROM dui.crashes
    WHERE accident_year NOT BETWEEN 2017 AND 2021
UNION ALL SELECT labels.status,'warning',count(a.status)
    FROM (VALUES ('missing_or_invalid_coordinates'), ('no_tract_match'), ('multiple_tract_matches')) labels(status)
    LEFT JOIN dui.assignments a USING (status) GROUP BY labels.status
UNION ALL SELECT 'likely_swapped_coordinates','warning',count(*) FROM dui.coordinate_diagnostics WHERE likely_swapped
UNION ALL SELECT 'coordinates_outside_tract_extent','warning',count(*) FROM dui.coordinate_diagnostics WHERE outside_tract_extent
UNION ALL SELECT 'tract_year_spikes','warning',count(*) FROM dui.tract_year_spikes
UNION ALL SELECT 'county_year_reconciliation','error',count(*)
    FROM inputs i FULL JOIN outcomes o USING (accident_year) FULL JOIN mapped m USING (accident_year)
    WHERE coalesce(i.total,0) <> coalesce(o.total,0) OR coalesce(o.assigned,0) <> coalesce(m.total,0);
$$;
