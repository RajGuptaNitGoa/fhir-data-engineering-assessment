CREATE OR ALTER VIEW reporting.ObservationTrends
AS
SELECT
    patient_reference,
    code,
    display,
    value_unit,
    CAST(effective_at AS date) AS observation_date,
    COUNT_BIG(*) AS observation_count,
    AVG(value_quantity) AS average_value,
    MIN(value_quantity) AS minimum_value,
    MAX(value_quantity) AS maximum_value
FROM clean.Observation
WHERE patient_reference IS NOT NULL
GROUP BY patient_reference, code, display, value_unit, CAST(effective_at AS date);
