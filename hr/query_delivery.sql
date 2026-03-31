-- QUERY: Time to fill by Request
WITH month_series AS (
    SELECT 
        (month_date + interval '1 month - 1 day')::date AS end_of_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
),
monthly_performance AS (
    SELECT 
        ms.end_of_month,
        rr.id,
        CASE 
            -- 1. Jika sudah closing sebelum akhir bulan: Cek apakah tepat waktu
            WHEN rr.closing_date <= ms.end_of_month AND rr.closing_date <= rr.due_date THEN 100
            
            -- 2. Jika sudah closing tapi terlambat
            WHEN rr.closing_date <= ms.end_of_month AND rr.closing_date > rr.due_date THEN 
                (EXTRACT(DAY FROM (rr.due_date - rr.request_date))::float / 
                 NULLIF(EXTRACT(DAY FROM (rr.closing_date - rr.request_date)), 0) * 100)

            -- 3. BELUM closing tapi sudah melewati due date (Kasus Februari Anda)
            WHEN (rr.closing_date IS NULL OR rr.closing_date > ms.end_of_month) 
                AND ms.end_of_month > rr.due_date THEN
                (EXTRACT(DAY FROM (rr.due_date - rr.request_date))::float / 
                 NULLIF(EXTRACT(DAY FROM (ms.end_of_month - rr.request_date)), 0) * 100)
            
            -- 4. Masih berjalan dan belum melewati due date
            ELSE 100 
        END AS dynamic_score
    FROM month_series ms
    INNER JOIN recruitment_request rr ON 
        rr.request_date <= ms.end_of_month -- Request sudah ada di bulan tersebut
        AND (rr.closing_date IS NULL OR rr.closing_date >= date_trunc('month', ms.end_of_month)) -- Masih relevan di bulan itu
    WHERE rr.state NOT IN ('draft', 'cancel') AND active = 'True' AND 
)
SELECT 
    end_of_month AS "time",
    AVG(dynamic_score) AS adherence_score
FROM monthly_performance
GROUP BY 1
ORDER BY 1;

-- QUERY: Time to Hire
WITH month_series AS (
    SELECT month_date
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
),
recruitment_monthly_score AS (
    -- Hitung skor rata-rata PER BULAN di sini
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
    WHERE stage_id = 5 AND $__timeFilter(ha.date_closed) AND ha.active = 'True' AND rr.reason_for_recruitment != 'talent'
    GROUP BY 1
)
SELECT
    m.month_date AS "time",
    -- Gunakan COALESCE di sini agar jika bulan kosong, skor tampil 100 (atau 0 sesuai kebijakan)
    COALESCE(rd.monthly_avg, 0) AS time_to_hire_score
FROM month_series m
INNER JOIN recruitment_monthly_score rd ON m.month_date = rd.month
ORDER BY 1;


-- QUERY: Payroll - On Time Delivery 
-- WITH month_series AS (
--     SELECT month_date
--     FROM generate_series(
--         date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
--         date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
--         '1 month'::interval
--     ) AS month_date
-- ),
-- payment_payroll AS (
    SELECT
        date_trunc('month', due_date) AS time,
        (COUNT(id) FILTER (WHERE is_on_time = TRUE) * 100) / NULLIF(COUNT(id), 0) AS on_time_rate
    FROM hr_payslip_run
    WHERE  $__timeFilter(due_date) AND state='paid'
    GROUP BY 1
-- )
-- SELECT 
--     m.month_date AS "time",
--     COALESCE(p.on_time_rate, 0) AS on_time_score
-- FROM month_series m
-- LEFT JOIN payment_payroll as p ON m.month_date = p.month
-- ORDER BY 1;


-- QUERY: Employment Contract Adherence
WITH month_series AS (
    SELECT 
        month_date AS start_of_month,
        (month_date + interval '1 month - 1 day') AS end_of_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
),
contract_data AS (
    SELECT 
        id,
        date_start::date,
        COALESCE(date_end, '2099-12-31')::date AS date_end,
        state
    FROM hr_contract
    WHERE state != 'cancel'
)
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
ORDER BY 1;


-- Permit Renewal On-Time Rate
WITH month_series AS (
    SELECT 
        month_date AS start_of_month,
        (month_date + interval '1 month - 1 day')::date AS end_of_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
), 
document_sequence AS (
    SELECT 
        contract_id,
        issue_date AS current_issue_date,
        expiry_date AS current_expiry_date,
        LEAD(issue_date) OVER (PARTITION BY contract_id ORDER BY issue_date) AS next_issue_date
    FROM base_document
)
SELECT
    ms.start_of_month AS "time",
    AVG(
        CASE 
            -- 1. DOKUMEN AKTIF/TERBARU: 
            -- Cek apakah pada akhir bulan ini, dokumen sudah expired tapi belum ada penggantinya
            WHEN ds.next_issue_date IS NULL THEN 
                CASE WHEN ds.current_expiry_date < ms.end_of_month THEN 0 ELSE 100 END
            
            -- 2. DOKUMEN HISTORIS: 
            -- Apakah dokumen pengganti terbit tepat waktu dibandingkan expiry dokumen lama?
            WHEN ds.next_issue_date <= ds.current_expiry_date THEN 100
            
            -- 3. ADA GAP (TERLAMBAT PERPANJANG):
            -- Berikan skor 0 pada SEMUA bulan yang berada di antara expiry lama dan issue baru
            WHEN ms.start_of_month > ds.current_expiry_date AND ms.start_of_month < ds.next_issue_date THEN 0
            
            -- Default aman
            ELSE 100 
        END
    ) AS contract_renewal_kpi
FROM month_series ms
-- Kita gunakan join yang mencakup semua dokumen yang relevan dengan bulan tersebut
INNER JOIN document_sequence ds ON 
    ds.current_issue_date <= ms.end_of_month 
    AND (ds.next_issue_date IS NULL OR ds.next_issue_date >= ms.start_of_month)
GROUP BY 1
ORDER BY 1;



-- QUERY: KPI Recruitment Time
WITH month_series AS (
    SELECT
        month_date,
        (month_date + interval '1 month - 1 day')::date AS end_of_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
),
monthly_performance AS (
    SELECT 
        ms.month_date,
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
        month_date AS "time",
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
        m.month_date AS "time",
        COALESCE(rd.monthly_avg, 0) AS time_to_hire_score
    FROM month_series m
    INNER JOIN recruitment_monthly_score rd ON m.month_date = rd.month
    ORDER BY 1
), 
recruitment_section_calculation AS (
    SELECT
        AVG(rs.adherence_score) AS avg_ttf_total,
        AVG(aps.time_to_hire_score) AS avg_tth_total
    FROM recruitment_score rs
    FULL OUTER JOIN application_score aps ON aps.time = rs.time
)
SELECT
    (
        COALESCE(avg_ttf_total * 50, 0) + 
        COALESCE(avg_tth_total * 50, 0)
    ) / 
    NULLIF(
        (CASE WHEN avg_ttf_total IS NOT NULL THEN 50 ELSE 0 END) +
        (CASE WHEN avg_tth_total IS NOT NULL THEN 50 ELSE 0 END),
        0
    ) AS final_recruitment_section_score
FROM recruitment_section_calculation;
-- , monthly_combined_score AS (
--     SELECT
--         pr.time AS month,
--         -- Gunakan logika Re-weighting per bulan
--         (
--             COALESCE(pr.adherence_score * 50, 0) + 
--             COALESCE(ec.time_to_hire_score * 50, 0)
--         ) / 
--         NULLIF(
--             (CASE WHEN pr.adherence_score IS NOT NULL THEN 50 ELSE 0 END) +
--             (CASE WHEN ec.time_to_hire_score IS NOT NULL THEN 50 ELSE 0 END),
--             0
--         ) AS monthly_weighted_average
--     FROM permit_renewal pr
--     LEFT JOIN employment_contract ec ON ec.time = pr.time
-- )
-- SELECT
--     AVG(monthly_weighted_average) AS final_recruitment_section_score_method_b
-- FROM monthly_combined_score;



-- QUERY: Payroll
WITH payroll_stats AS (
    SELECT 
        date_trunc('month', due_date) AS time,
        (COUNT(id) FILTER (WHERE is_on_time = TRUE) * 100) / NULLIF(COUNT(id), 0) AS payroll_score_month
    FROM hr_payslip_run
    WHERE $__timeFilter(due_date) AND state='paid'
    GROUP BY 1
)
SELECT AVG(payroll_score_month) AS payroll_section_score
FROM payroll_stats;



-- QUERY: KPI Legal
WITH month_series AS (
    SELECT 
        month_date AS start_of_month,
        (month_date + interval '1 month - 1 day') AS end_of_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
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
legal_section_calculation AS (
    SELECT
        AVG(ec.contract_performance_rate) AS avg_ec_total,
        AVG(pr.contract_renewal_kpi) AS avg_pr_total
    FROM employment_contract ec
    FULL OUTER JOIN  permit_renewal pr ON pr.time = ec.time
)
SELECT
    (
        COALESCE(avg_ec_total * 50, 0) + 
        COALESCE(avg_pr_total * 50, 0)
    ) / 
    NULLIF(
        (CASE WHEN avg_ec_total IS NOT NULL THEN 50 ELSE 0 END) +
        (CASE WHEN avg_pr_total IS NOT NULL THEN 50 ELSE 0 END),
        0
    ) AS final_legal_section_score
FROM legal_section_calculation;



-- Total KPI
WITH month_series AS (
    SELECT 
        month_date AS start_of_month,
        (month_date + interval '1 month - 1 day') AS end_of_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
),
-- RECRUITMENT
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
-- PAYROLL
payroll_stats AS (
    SELECT 
        date_trunc('month', hpr.due_date) AS time,
        (COUNT(hpr.id) FILTER (WHERE hpr.is_on_time = TRUE) * 100) / NULLIF(COUNT(hpr.id), 0) AS payroll_score_month
    FROM hr_payslip_run hpr
    LEFT JOIN month_series ms ON ms.start_of_month = date_trunc('month', hpr.due_date)
    WHERE $__timeFilter(due_date) AND state='paid'
    GROUP BY 1
),
-- LEGAL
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
-- MERGE
section_averages AS (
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
weighted_sections AS (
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
    FROM section_averages sa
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
FROM weighted_sections;