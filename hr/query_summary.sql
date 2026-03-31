-- KPI Safety
WITH month_series AS (
    SELECT 
        month_date AS start_of_month,
        EXTRACT(DAY FROM (month_date + interval '1 month - 1 day')) / 7.0 AS weeks_in_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
),
department_list AS (
    SELECT id FROM hr_department WHERE id IN (30)
),
all_combinations AS (
    SELECT m.start_of_month, m.weeks_in_month, d.id AS dept_id
    FROM month_series m
    CROSS JOIN department_list d
),
incident_summary AS (
    SELECT 
        date_trunc('month', date) AS time,
        department_id,
        COUNT(id) FILTER (WHERE incident_type = 'accident' AND is_lti = TRUE) AS total_lti,
        COUNT(id) FILTER (WHERE incident_type != 'accident') AS total_unsafe,
        EXTRACT(DAY FROM (date_trunc('month', date) + interval '1 month - 1 day')) / 7.0 AS weeks_in_month
    FROM work_incident
    WHERE $__timeFilter(date) AND department_id IN (30)
    GROUP BY 1, 2
)
SELECT 
    AVG(
        (CASE WHEN COALESCE(s.total_lti, 0) > 0 THEN 0 ELSE 100 END * 0.75) + 
        (CASE 
            WHEN COALESCE(s.total_unsafe, 0) = 0 THEN 100
            WHEN s.total_unsafe >= (ac.weeks_in_month * 5) THEN 0
            ELSE (100 - (CAST(s.total_unsafe AS FLOAT) / (ac.weeks_in_month * 5) * 100))
        END * 0.25)
    ) AS "Total KPI"
FROM all_combinations ac
LEFT JOIN incident_summary s ON ac.start_of_month = s.time AND ac.dept_id = s.department_id;


-- KPI Delivery
monthly_performance AS (
    SELECT 
        ms.start_of_month,
        rr.id,
        CASE 
            WHEN rr.closing_date <= ms.end_of_month AND rr.closing_date <= rr.due_date THEN 100
            WHEN rr.closing_date <= ms.end_of_month AND rr.closing_date > rr.due_date THEN 
                (EXTRACT(DAY FROM (rr.due_date - rr.request_date))::float / 
                 NULLIF(EXTRACT(DAY FROM (rr.closing_date - rr.request_date)), 0) * 100)
            WHEN (rr.closing_date IS NULL OR rr.closing_date > ms.end_of_month) 
                AND ms.end_of_month > rr.due_date THEN
                (EXTRACT(DAY FROM (rr.due_date - rr.request_date))::float / 
                 NULLIF(EXTRACT(DAY FROM (ms.end_of_month - rr.request_date)), 0) * 100)
            ELSE 100 
        END AS dynamic_score
    FROM month_series ms
    INNER JOIN recruitment_request rr ON 
        rr.request_date <= ms.end_of_month
        AND (rr.closing_date IS NULL OR rr.closing_date >= date_trunc('month', ms.end_of_month))
    WHERE rr.state NOT IN ('draft', 'cancel') AND active = 'True' 
),
recruitment_score AS (
    SELECT 
        start_of_month AS "time",
        AVG(dynamic_score) AS adherence_score
    FROM monthly_performance
    GROUP BY 1
    ORDER BY 1
),
recruitment_monthly_score AS (
    SELECT
        date_trunc('month', ha.date_closed) AS month,
        AVG(
            CASE
                WHEN NULLIF(ha.time_to_hire, 0) <= 21 THEN 100
                ELSE (21.0 / NULLIF(ha.time_to_hire, 0) * 100)
            END
        ) AS monthly_avg
        
    FROM hr_applicant ha
    LEFT JOIN recruitment_request rr ON rr.id = ha.request_id
    WHERE 
        stage_id = 5 
        AND $__timeFilter(ha.date_closed) 
        AND ha.active = 'True' 
        AND rr.reason_for_recruitment != 'talent'
    GROUP BY 1
),
application_score AS (
    SELECT
        m.start_of_month AS "time",
        COALESCE(rd.monthly_avg, 0) AS time_to_hire_score
    FROM month_series m
    INNER JOIN recruitment_monthly_score rd ON m.start_of_month = rd.month
    ORDER BY 1
), 
payroll_stats AS (
    SELECT 
        date_trunc('month', hpr.due_date) AS time,
        (COUNT(hpr.id) FILTER (WHERE hpr.is_on_time = TRUE) * 100) / NULLIF(COUNT(hpr.id), 0) AS payroll_score_month
    FROM hr_payslip_run hpr
    LEFT JOIN month_series ms ON ms.start_of_month = date_trunc('month', hpr.due_date)
    WHERE $__timeFilter(due_date) AND state='paid'
    GROUP BY 1
),
contract_data AS (
    SELECT 
        id,
        date_start::date,
        COALESCE(date_end, '2099-12-31')::date AS date_end,
        state
    FROM hr_contract
    WHERE state != 'cancel'
),
employment_contract AS (
    SELECT 
        ms.start_of_month AS "time",
        (
            (COUNT(cd.id) FILTER (WHERE cd.state IN ('open', 'close'))) -  
            (COUNT(cd.id) FILTER (WHERE cd.state = 'cutoff'))
        ) * 100.0 / NULLIF(COUNT(cd.id), 0) AS contract_performance_rate
    FROM month_series ms
    LEFT JOIN contract_data cd ON 
        cd.date_start <= ms.end_of_month AND 
        cd.date_end >= ms.start_of_month
    GROUP BY 1
    ORDER BY 1
),
document_sequence AS (
    SELECT 
        contract_id,
        issue_date AS current_issue_date,
        expiry_date AS current_expiry_date,
        LEAD(issue_date) OVER (PARTITION BY contract_id ORDER BY issue_date) AS next_issue_date
    FROM base_document
),
permit_renewal AS (
    SELECT
        ms.start_of_month AS "time",
        AVG(
            CASE 
                WHEN ds.next_issue_date IS NULL THEN 
                    CASE WHEN ds.current_expiry_date < ms.end_of_month THEN 0 ELSE 100 END
                WHEN ds.next_issue_date <= ds.current_expiry_date THEN 100
                WHEN ms.start_of_month > ds.current_expiry_date AND ms.start_of_month < ds.next_issue_date THEN 0
                ELSE 100 
            END
        ) AS contract_renewal_kpi
    FROM month_series ms
    INNER JOIN document_sequence ds ON 
        ds.current_issue_date <= ms.end_of_month 
        AND (ds.next_issue_date IS NULL OR ds.next_issue_date >= ms.start_of_month)
    GROUP BY 1
    ORDER BY 1
),
delivery_section_averages AS (
    SELECT 
        AVG(rs.adherence_score) AS score_ttf,
        AVG(aps.time_to_hire_score) AS score_tth,
        AVG(payroll_score_month) AS score_payroll,
        AVG(ec.contract_performance_rate) AS score_contract,
        AVG(pr.contract_renewal_kpi) AS score_permit
    FROM month_series ms
    LEFT JOIN payroll_stats ps ON ps.time = ms.start_of_month 
    LEFT JOIN recruitment_score rs ON rs.time = ms.start_of_month
    LEFT JOIN application_score aps ON aps.time = ms.start_of_month
    LEFT JOIN employment_contract ec ON ec.time = ms.start_of_month
    LEFT JOIN permit_renewal pr ON ec.time = ms.start_of_month
),
delivery_weighted_sections AS (
    SELECT
        (
            (COALESCE(score_ttf,0) + COALESCE(score_tth,0)) / 
            NULLIF((
                CASE WHEN score_ttf IS NOT NULL THEN 1 ELSE 0 END + 
                CASE WHEN score_tth IS NOT NULL THEN 1 ELSE 0 END
            ), 0)
        ) AS recruitment_section,
        sa.score_payroll AS payroll_section,
        (
            (COALESCE(score_contract,0) + COALESCE(score_permit,0)) / 
            NULLIF((
                CASE WHEN score_contract IS NOT NULL THEN 1 ELSE 0 END + 
                CASE WHEN score_permit IS NOT NULL THEN 1 ELSE 0 END
            ), 0)
        ) AS legal_section
    FROM delivery_section_averages sa
)
SELECT 
    (
        COALESCE(recruitment_section * 0.50, 0) +
        COALESCE(payroll_section * 0.20, 0)+ 
        COALESCE(legal_section * 0.30, 0)
    ) / NULLIF(
        (CASE WHEN recruitment_section IS NOT NULL THEN 0.50 ELSE 0 END) +
        (CASE WHEN payroll_section IS NOT NULL THEN 0.20 ELSE 0 END)+
        (CASE WHEN legal_section IS NOT NULL THEN 0.30 ELSE 0 END),
        0
    ) AS final_kpi_delivery_score
FROM delivery_weighted_sections;


-- KPI Quality
WITH employee_data AS (
    SELECT 
        id,
        service_start_date::date,
        COALESCE(departure_date, '2099-12-31')::date AS departure_date,
        active
    FROM hr_employee
    WHERE service_start_date IS NOT NULL
), 
retention_rate_score AS (
    SELECT 
        (
            (
            COUNT(ed.id) FILTER (
                WHERE ed.service_start_date <= date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC') AND ed.departure_date >= date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC')
            )
            ) - 
            (
            COUNT(ed.id) FILTER (
                WHERE ed.service_start_date >= date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC') AND ed.service_start_date <= date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC')
            )
            )
        ) * 100.0 / NULLIF(
            COUNT(ed.id) FILTER (
            WHERE ed.service_start_date <= date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC') AND ed.departure_date >= date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC')
            ), 
            0
        ) AS retention_rate
    FROM employee_data ed
),
payroll_rate_score AS (
    SELECT
        (
            ( (SUM(hpr.payslip_count)::decimal - SUM(hpr.ticket_count)::decimal) / SUM(hpr.payslip_count)::decimal ) * 100
        ) AS score
    FROM hr_payslip_run hpr
    WHERE $__timeFilter(hpr.due_date) AND state = 'paid'
),
manager_satisfaction_score AS (
    SELECT
        AVG(sub.score_per_input) AS global_avg_score
    FROM (
        SELECT
            suil.user_input_id,
            SUM(suil.value_numerical_box) AS score_per_input
        FROM survey_user_input_line suil
        LEFT JOIN survey_survey ss ON ss.id = suil.survey_id
        WHERE 
            ss.category_id IN (1) AND $__timeFilter(suil.create_date) 
        GROUP BY 1
    ) sub
),
quality_weighted_sections AS (
    SELECT 
        LEAST (COALESCE(rrs.retention_rate, 0) / 90.0 * 100, 100) AS retention_rate_section,
        LEAST (COALESCE(mss.global_avg_score, 0) / 80.0 * 100, 100) AS manager_satisfaction_section,
        COALESCE(prs.score, 0) AS payroll_rate_section
    FROM retention_rate_score rrs
    CROSS JOIN manager_satisfaction_score mss
    CROSS JOIN payroll_rate_score prs
)
SELECT 
    (
        COALESCE(retention_rate_section * 0.10, 0) + 
        COALESCE(manager_satisfaction_section * 0.10, 0) +
        COALESCE(payroll_rate_section * 0.10, 0)
    ) / NULLIF(
        (CASE WHEN retention_rate_section IS NOT NULL THEN 0.10 ELSE 0 END) +
        (CASE WHEN manager_satisfaction_section IS NOT NULL THEN 0.10 ELSE 0 END) +
        (CASE WHEN payroll_rate_section IS NOT NULL THEN 0.10 ELSE 0 END),
        0
    ) AS final_kpi_quality_score
FROM quality_weighted_sections



-- KPI Costing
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
costing_weighted_sections AS (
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
FROM costing_weighted_sections




-- 1. COMMON TIME SERIES GENERATOR
WITH month_series AS (
    SELECT 
        month_date AS start_of_month,
        (month_date + interval '1 month - 1 day')::date AS end_of_month,
        EXTRACT(DAY FROM (month_date + interval '1 month - 1 day')) / 7.0 AS weeks_in_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
),

-- 2. SAFETY MONTHLY
safety_monthly AS (
    SELECT 
        date_trunc('month', date) AS time,
        COUNT(id) FILTER (WHERE incident_type = 'accident' AND is_lti = TRUE) AS total_lti,
        COUNT(id) FILTER (WHERE incident_type != 'accident') AS total_unsafe
    FROM work_incident
    WHERE $__timeFilter(date) AND department_id IN (30)
    GROUP BY 1
),
safety_final AS (
    SELECT 
        ms.start_of_month AS time,
        (CASE WHEN COALESCE(s.total_lti, 0) > 0 THEN 0 ELSE 100 END * 0.75) + 
        (CASE 
            WHEN COALESCE(s.total_unsafe, 0) = 0 THEN 100
            WHEN s.total_unsafe >= (ms.weeks_in_month * 5) THEN 0
            ELSE (100 - (CAST(s.total_unsafe AS FLOAT) / (ms.weeks_in_month * 5) * 100))
        END * 0.25) AS score
    FROM month_series ms
    LEFT JOIN safety_monthly s ON ms.start_of_month = s.time
),

-- 3. DELIVERY MONTHLY
delivery_final AS (
    SELECT 
        ms.start_of_month AS time,
        -- Recruitment Section (50%)
        ( (COALESCE(AVG(CASE 
            WHEN rr.closing_date <= ms.end_of_month AND rr.closing_date <= rr.due_date THEN 100
            WHEN rr.closing_date <= ms.end_of_month AND rr.closing_date > rr.due_date THEN 
                (EXTRACT(DAY FROM (rr.due_date - rr.request_date))::float / NULLIF(EXTRACT(DAY FROM (rr.closing_date - rr.request_date)), 0) * 100)
            WHEN (rr.closing_date IS NULL OR rr.closing_date > ms.end_of_month) AND ms.end_of_month > rr.due_date THEN
                (EXTRACT(DAY FROM (rr.due_date - rr.request_date))::float / NULLIF(EXTRACT(DAY FROM (ms.end_of_month - rr.request_date)), 0) * 100)
            ELSE 100 END), 0) + 
           COALESCE(AVG(ha.time_score), 0) ) / 2 * 0.50 ) +
        -- Payroll Section (20%)
        ( COALESCE(AVG(ps.payroll_score), 0) * 0.20 ) +
        -- Legal Section (30%)
        ( COALESCE(AVG(ec.contract_score), 0) * 0.30 ) AS score
    FROM month_series ms
    LEFT JOIN recruitment_request rr ON rr.request_date <= ms.end_of_month AND (rr.closing_date IS NULL OR rr.closing_date >= ms.start_of_month) AND rr.state NOT IN ('draft', 'cancel') AND rr.active = 'True'
    LEFT JOIN (
        SELECT date_trunc('month', date_closed) as month, 
        AVG(CASE WHEN NULLIF(time_to_hire, 0) <= 21 THEN 100 ELSE (21.0/time_to_hire*100) END) as time_score
        FROM hr_applicant WHERE stage_id = 5 AND active = 'True' GROUP BY 1
    ) ha ON ha.month = ms.start_of_month
    LEFT JOIN (
        SELECT date_trunc('month', due_date) as month, 
        (COUNT(id) FILTER (WHERE is_on_time = TRUE) * 100.0) / NULLIF(COUNT(id), 0) as payroll_score
        FROM hr_payslip_run WHERE state='paid' GROUP BY 1
    ) ps ON ps.month = ms.start_of_month
    LEFT JOIN (
        SELECT ms_inner.start_of_month as month,
        (COUNT(cd.id) FILTER (WHERE cd.state IN ('open', 'close')) - COUNT(cd.id) FILTER (WHERE cd.state = 'cutoff')) * 100.0 / NULLIF(COUNT(cd.id), 0) as contract_score
        FROM month_series ms_inner
        LEFT JOIN hr_contract cd ON cd.date_start <= ms_inner.end_of_month AND COALESCE(cd.date_end, '2099-12-31')::date >= ms_inner.start_of_month
        WHERE cd.state != 'cancel' GROUP BY 1
    ) ec ON ec.month = ms.start_of_month
    GROUP BY 1
),

-- 4. QUALITY MONTHLY
quality_final AS (
    SELECT 
        ms.start_of_month AS time,
        (COALESCE(LEAST(qr.rate/90.0*100, 100),0)*0.1 + 
         COALESCE(LEAST(qs.avg_sat/80.0*100,100),0)*0.1 + 
         COALESCE(qp.score,0)*0.1) / 0.3 AS score
    FROM month_series ms
    LEFT JOIN (
        SELECT ms_inner.start_of_month as month,
        ((COUNT(id) FILTER (WHERE service_start_date <= ms_inner.end_of_month AND departure_date >= ms_inner.end_of_month)) - 
         (COUNT(id) FILTER (WHERE service_start_date >= ms_inner.start_of_month AND service_start_date <= ms_inner.end_of_month))
        ) * 100.0 / NULLIF(COUNT(id) FILTER (WHERE service_start_date <= ms_inner.start_of_month AND departure_date >= ms_inner.start_of_month), 0) AS rate
        FROM month_series ms_inner
        LEFT JOIN hr_employee ed ON ed.service_start_date <= ms_inner.end_of_month AND COALESCE(ed.departure_date, '2099-12-31')::date >= ms_inner.start_of_month
        WHERE ed.service_start_date IS NOT NULL GROUP BY 1
    ) qr ON qr.month = ms.start_of_month
    LEFT JOIN (
        SELECT date_trunc('month', due_date) as month,
        ((SUM(payslip_count)::decimal - SUM(ticket_count)::decimal) / NULLIF(SUM(payslip_count),0)::decimal) * 100 AS score
        FROM hr_payslip_run WHERE state = 'paid' GROUP BY 1
    ) qp ON qp.month = ms.start_of_month
    LEFT JOIN (
        SELECT date_trunc('month', suil.create_date) as month, AVG(score_per_input) as avg_sat FROM (
            SELECT date_trunc('month', suil.create_date) as dt, user_input_id, SUM(value_numerical_box) as score_per_input 
            FROM survey_user_input_line suil
            LEFT JOIN survey_survey ss ON ss.id = suil.survey_id WHERE ss.category_id IN (1) GROUP BY 1, 2
        ) sub GROUP BY 1
    ) qs ON qs.month = ms.start_of_month
),

-- 5. COSTING MONTHLY
costing_final AS (
    SELECT 
        ms.start_of_month AS time,
        (COALESCE(LEAST(((working_d - uns_abs)*100/NULLIF(working_d,0))/95.0*100,100),0)*0.3 + 
         COALESCE(LEAST(10.0/(NULLIF(ot_h,0)/(NULLIF(working_h,0)+NULLIF(ot_h,0))*100)*100,100),0)*0.2) / 0.5 AS score
    FROM month_series ms
    LEFT JOIN (
        SELECT date_trunc('month', date) as month, SUM(duration) as working_h, SUM(duration)/8 as working_d, SUM(duration) FILTER (WHERE work_entry_type_id NOT IN (1,7))/8 as uns_abs
        FROM hr_work_entry WHERE active = 'True' GROUP BY 1
    ) cb ON cb.month = ms.start_of_month
    LEFT JOIN (
        SELECT date_trunc('month', date) as month, SUM(actual_hours) as ot_h 
        FROM hr_overtime WHERE active = 'True' AND state = 'approved' GROUP BY 1
    ) ot ON ot.month = ms.start_of_month
)

-- FINAL TREND OUTPUT
SELECT 
    ms.start_of_month AS "time",
    ( (COALESCE(s.score, 0) * 0.30) + 
      (COALESCE(d.score, 0) * 0.20) + 
      (COALESCE(q.score, 0) * 0.25) + 
      (COALESCE(c.score, 0) * 0.25) ) AS "Grand KPI Score"
FROM month_series ms
LEFT JOIN safety_final s ON s.time = ms.start_of_month
LEFT JOIN delivery_final d ON d.time = ms.start_of_month
LEFT JOIN quality_final q ON q.time = ms.start_of_month
LEFT JOIN costing_final c ON c.time = ms.start_of_month
ORDER BY 1;