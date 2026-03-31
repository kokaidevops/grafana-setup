-- Query: Attendance Compliance
SELECT 
    date_trunc('month', hwe.date) AS month,
    (SUM(hwe.duration)/8) AS "Total Working Days",
    (SUM(hwe.duration) FILTER (WHERE work_entry_type_id NOT IN (1,7)) /8) AS "Total Unplanned Absences"
FROM hr_work_entry hwe
WHERE hwe.active = 'True' AND $__timeFilter(hwe.date)
GROUP BY 1
ORDER BY 1

-- Query: Score Attendance Compliance / Month - 30 %
WITH work_entry_data AS (
    SELECT 
        date_trunc('month', hwe.date) AS month,
        (SUM(hwe.duration)/8) AS total_working_days,
        (SUM(hwe.duration) FILTER (WHERE work_entry_type_id NOT IN (1,7)) /8) AS total_unplanned_absences
    FROM hr_work_entry hwe
    WHERE hwe.active = 'True' AND $__timeFilter(hwe.date)
    GROUP BY 1
    ORDER BY 1
)
SELECT
    wed.month,
    (NULLIF(wed.total_working_days, 0) - NULLIF(wed.total_unplanned_absences, 0)) * 100 / NULLIF(wed.total_working_days, 0) AS score
FROM work_entry_data wed

-- Query: Score Attendance Compliance
WITH work_entry_data AS (
    SELECT 
        (SUM(hwe.duration)/8) AS total_working_days,
        (SUM(hwe.duration) FILTER (WHERE work_entry_type_id NOT IN (1,7)) /8) AS total_unplanned_absences
    FROM hr_work_entry hwe
    WHERE hwe.active = 'True' AND $__timeFilter(hwe.date)
)
SELECT
    (NULLIF(wed.total_working_days, 0) - NULLIF(wed.total_unplanned_absences, 0)) * 100 / NULLIF(wed.total_working_days, 0) AS score
FROM work_entry_data wed

-- Query: KPI Attendance Compliance
WITH work_entry_data AS (
    SELECT 
        (SUM(hwe.duration)/8) AS total_working_days,
        (SUM(hwe.duration) FILTER (WHERE work_entry_type_id NOT IN (1,7)) /8) AS total_unplanned_absences
    FROM hr_work_entry hwe
    WHERE hwe.active = 'True' AND $__timeFilter(hwe.date)
),
attendance_compliance_score AS (
    SELECT
        (NULLIF(wed.total_working_days, 0) - NULLIF(wed.total_unplanned_absences, 0)) * 100 / NULLIF(wed.total_working_days, 0) AS score
    FROM work_entry_data wed
)
SELECT
    LEAST (
        COALESCE(score, 0) / 95.0 * 100,
        100
    ) AS score
FROM attendance_compliance_score




-- Query: Overtime Ratio
WITH work_entry_data AS (
    SELECT 
        date_trunc('month', hwe.date) AS month,
        SUM(hwe.duration) AS total_working_hours
    FROM hr_work_entry hwe
    WHERE hwe.active = 'True' AND $__timeFilter(hwe.date)
    GROUP BY 1
    ORDER BY 1
),
overtime_data AS (
    SELECT
        date_trunc('month', ho.date) AS month,
        SUM(ho.actual_hours) AS total_overtime_hours
    FROM hr_overtime ho
    WHERE ho.active = 'True' AND $__timeFilter(ho.date) AND ho.state = 'approved'
    GROUP BY 1
    ORDER BY 1
)
SELECT
    wed.month,
    wed.total_working_hours AS "Total Working Hours",
    od.total_overtime_hours AS "Total Overtime Hours"
FROM work_entry_data wed
FULL OUTER JOIN overtime_data od ON od.month = wed.month

-- Query: Score Overtime Ratio / Month - 20 %
WITH work_entry_data AS (
    SELECT 
        date_trunc('month', hwe.date) AS month,
        SUM(hwe.duration) AS total_working_hours
    FROM hr_work_entry hwe
    WHERE hwe.active = 'True' AND $__timeFilter(hwe.date)
    GROUP BY 1
    ORDER BY 1  
),
overtime_data AS (
    SELECT
        date_trunc('month', ho.date) AS month,
        SUM(ho.actual_hours) AS total_overtime_hours
    FROM hr_overtime ho
    WHERE ho.active = 'True' AND $__timeFilter(ho.date) AND ho.state = 'approved'
    GROUP BY 1
    ORDER BY 1
)
SELECT
    wed.month,
    NULLIF(od.total_overtime_hours, 0) / ( NULLIF(wed.total_working_hours, 0) + NULLIF(od.total_overtime_hours, 0) ) * 100 AS score
FROM work_entry_data wed
FULL OUTER JOIN overtime_data od ON od.month = wed.month

-- Query: Score Overtime Ratio
WITH work_entry_data AS (
    SELECT 
        SUM(hwe.duration) AS total_working_hours
    FROM hr_work_entry hwe
    WHERE hwe.active = 'True' AND $__timeFilter(hwe.date)
),
overtime_data AS (
    SELECT
        SUM(ho.actual_hours) AS total_overtime_hours
    FROM hr_overtime ho
    WHERE ho.active = 'True' AND $__timeFilter(ho.date) AND ho.state = 'approved'
)
SELECT
    NULLIF(od.total_overtime_hours, 0) / ( NULLIF(wed.total_working_hours, 0)  + NULLIF(od.total_overtime_hours, 0) ) * 100 AS score
FROM work_entry_data wed
CROSS JOIN overtime_data od

-- Query: KPI Overtime Ratio
WITH work_entry_data AS (
    SELECT 
        SUM(hwe.duration) AS total_working_hours
    FROM hr_work_entry hwe
    WHERE hwe.active = 'True' AND $__timeFilter(hwe.date)
),
overtime_data AS (
    SELECT
        SUM(ho.actual_hours) AS total_overtime_hours
    FROM hr_overtime ho
    WHERE ho.active = 'True' AND $__timeFilter(ho.date) AND ho.state = 'approved'
),
overtime_ratio_score AS (
    SELECT
        NULLIF(od.total_overtime_hours, 0) / ( NULLIF(wed.total_working_hours, 0)  + NULLIF(od.total_overtime_hours, 0) ) * 100 AS score
    FROM work_entry_data wed
    CROSS JOIN overtime_data od
)
SELECT
    LEAST (
        10.0 / COALESCE(score, 0) * 100,
        100
    ) AS score
FROM overtime_ratio_score




-- Query: KPI Costing
WITH work_entry_data AS (
    SELECT 
        SUM(hwe.duration) AS total_working_hours,
        (SUM(hwe.duration)/8) AS total_working_days,
        (SUM(hwe.duration) FILTER (WHERE work_entry_type_id NOT IN (1,7)) /8) AS total_unplanned_absences
    FROM hr_work_entry hwe
    WHERE hwe.active = 'True' AND $__timeFilter(hwe.date)
),
overtime_data AS (
    SELECT
        SUM(ho.actual_hours) AS total_overtime_hours
    FROM hr_overtime ho
    WHERE ho.active = 'True' AND $__timeFilter(ho.date) AND ho.state = 'approved'
),
attendance_compliance_score AS (
    SELECT
        (NULLIF(wed.total_working_days, 0) - NULLIF(wed.total_unplanned_absences, 0)) * 100 / NULLIF(wed.total_working_days, 0) AS score
    FROM work_entry_data wed
),
overtime_ratio_score AS (
    SELECT
        NULLIF(od.total_overtime_hours, 0) / ( NULLIF(wed.total_working_hours, 0)  + NULLIF(od.total_overtime_hours, 0) ) * 100 AS score
    FROM work_entry_data wed
    CROSS JOIN overtime_data od
),
weighted_sections AS (
    SELECT
        LEAST (COALESCE(acs.score, 0) / 95.0 * 100, 100) AS attendance_compliance_section,
        LEAST (10.0 / COALESCE(ors.score, 0) * 100, 100) AS overtime_ration_section
    FROM attendance_compliance_score acs
    CROSS JOIN overtime_ratio_score ors
)
SELECT
    (
        COALESCE(attendance_compliance_section * 0.30, 0) + 
        COALESCE(overtime_ration_section * 0.20, 0)
    ) / NULLIF(
        (CASE WHEN attendance_compliance_section IS NOT NULL THEN 0.30 ELSE 0 END) +
        (CASE WHEN overtime_ration_section IS NOT NULL THEN 0.20 ELSE 0 END),
        0
    ) AS final_kpi_costing_score
FROM weighted_sections
