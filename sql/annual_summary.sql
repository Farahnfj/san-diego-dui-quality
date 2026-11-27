CREATE OR REPLACE VIEW dui.annual_summary AS
SELECT accident_year,
       count(*) AS study_records,
       count(*) FILTER (WHERE status = 'assigned') AS assigned,
       count(*) FILTER (WHERE status = 'missing_or_invalid_coordinates') AS missing_or_invalid_coordinates,
       count(*) FILTER (WHERE status = 'no_tract_match') AS no_tract_match,
       count(*) FILTER (WHERE status = 'multiple_tract_matches') AS multiple_tract_matches
FROM dui.assignments
GROUP BY accident_year;
