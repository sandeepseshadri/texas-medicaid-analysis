-- =============================================================================
-- TEXAS MEDICAID DENTAL ANALYSIS — SQL QUERIES
-- =============================================================================
-- Database: medicaid_tx (ClickHouse)
-- Approach: Start from servicing providers who are dentists (taxonomy 1223%),
--           then analyze all their billing activity.
-- Companion to: texas_dental_analysis.ipynb
--
-- Performance note: Use JOIN + UNION ALL pattern instead of EXISTS subqueries.
-- EXISTS is extremely slow on ClickHouse (correlated subquery per row).
-- =============================================================================


-- =============================================================================
-- PART 1: WHO ARE THE DENTAL SERVICING PROVIDERS?
-- =============================================================================

-- Query 1: Count of dentist servicing providers — TX vs out-of-state
SELECT 'Texas' as source, COUNT(*) as num_dentists
FROM texas_providers
WHERE taxonomy_code LIKE '1223%'
UNION ALL
SELECT 'Out-of-State' as source, COUNT(*) as num_dentists
FROM all_servicing_providers
WHERE taxonomy_code LIKE '1223%';


-- Query 2: Dental taxonomy sub-specialties
SELECT
    taxonomy_code,
    COUNT(*) as num_providers
FROM (
    SELECT taxonomy_code FROM texas_providers WHERE taxonomy_code LIKE '1223%'
    UNION ALL
    SELECT taxonomy_code FROM all_servicing_providers WHERE taxonomy_code LIKE '1223%'
)
GROUP BY taxonomy_code
ORDER BY num_providers DESC;


-- Query 3: Top TX cities by number of dentist providers
SELECT
    upper(city) as city,
    COUNT(*) as num_dentists
FROM texas_providers
WHERE taxonomy_code LIKE '1223%'
  AND city IS NOT NULL
GROUP BY city
ORDER BY num_dentists DESC
LIMIT 20;


-- Query 4: Out-of-state servicing dentists — which states?
SELECT
    state,
    COUNT(*) as num_dentists
FROM all_servicing_providers
WHERE taxonomy_code LIKE '1223%'
  AND state IS NOT NULL
  AND state != 'TX'
GROUP BY state
ORDER BY num_dentists DESC
LIMIT 20;


-- =============================================================================
-- PART 2: WHAT DO DENTISTS BILL FOR?
-- =============================================================================

-- Query 5: Total spending by year on claims where a dentist was the servicing provider
-- UNION ALL needed because servicing dentists span two tables (TX + out-of-state)
-- Aggregate the UNION results by year in application code
SELECT
    substring(s.CLAIM_FROM_MONTH, 1, 4) as year,
    round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
    SUM(s.TOTAL_CLAIMS) as total_claims,
    COUNT(DISTINCT s.SERVICING_PROVIDER_NPI_NUM) as unique_dentists
FROM texas_medicaid_spending s
JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
WHERE p.taxonomy_code LIKE '1223%'
GROUP BY year

UNION ALL

SELECT
    substring(s.CLAIM_FROM_MONTH, 1, 4) as year,
    round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
    SUM(s.TOTAL_CLAIMS) as total_claims,
    COUNT(DISTINCT s.SERVICING_PROVIDER_NPI_NUM) as unique_dentists
FROM texas_medicaid_spending s
JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
WHERE sp.taxonomy_code LIKE '1223%'
GROUP BY year;


-- Query 6: Dental spending as % of total Medicaid spending by year
WITH dental_spending AS (
    SELECT substring(s.CLAIM_FROM_MONTH, 1, 4) as year, SUM(s.TOTAL_PAID) as dental_paid
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND p.taxonomy_code LIKE '1223%'
    GROUP BY year
    UNION ALL
    SELECT substring(s.CLAIM_FROM_MONTH, 1, 4) as year, SUM(s.TOTAL_PAID) as dental_paid
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND sp.taxonomy_code LIKE '1223%'
    GROUP BY year
),
dental_by_year AS (
    SELECT year, SUM(dental_paid) as dental_paid FROM dental_spending GROUP BY year
),
total_by_year AS (
    SELECT substring(CLAIM_FROM_MONTH, 1, 4) as year, SUM(TOTAL_PAID) as total_paid
    FROM texas_medicaid_spending GROUP BY year
)
SELECT t.year, d.dental_paid, t.total_paid,
    round(d.dental_paid / t.total_paid * 100, 2) as dental_pct
FROM total_by_year t
JOIN dental_by_year d ON d.year = t.year
ORDER BY t.year;


-- Query 6b: Dental spending per beneficiary over time
-- Answers: is the spending increase volume-driven (FFCRA enrollment) or cost-per-patient?
SELECT year,
    SUM(paid) as total_paid, SUM(claims) as total_claims, SUM(benes) as total_benes,
    round(SUM(paid) / SUM(benes), 2) as paid_per_bene,
    round(SUM(claims) / SUM(benes), 2) as claims_per_bene
FROM (
    SELECT substring(s.CLAIM_FROM_MONTH, 1, 4) as year,
        SUM(s.TOTAL_PAID) as paid, SUM(s.TOTAL_CLAIMS) as claims,
        SUM(s.TOTAL_UNIQUE_BENEFICIARIES) as benes
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
    WHERE p.taxonomy_code LIKE '1223%'
    GROUP BY year
    UNION ALL
    SELECT substring(s.CLAIM_FROM_MONTH, 1, 4) as year,
        SUM(s.TOTAL_PAID) as paid, SUM(s.TOTAL_CLAIMS) as claims,
        SUM(s.TOTAL_UNIQUE_BENEFICIARIES) as benes
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
    WHERE sp.taxonomy_code LIKE '1223%'
    GROUP BY year
)
GROUP BY year
ORDER BY year;


-- Query 7: Top 25 HCPCS codes billed by dentist servicing providers
SELECT code, description, SUM(paid_millions) as paid_millions,
       SUM(total_claims) as total_claims, SUM(beneficiaries) as beneficiaries
FROM (
    SELECT s.HCPCS_CODE as code, COALESCE(h.short_description, d.short_description) as description,
        round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
        SUM(s.TOTAL_CLAIMS) as total_claims,
        SUM(s.TOTAL_UNIQUE_BENEFICIARIES) as beneficiaries
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND p.taxonomy_code LIKE '1223%'
    LEFT JOIN hcpcs_codes h ON h.code = s.HCPCS_CODE
    LEFT JOIN cdt_codes d ON d.code = s.HCPCS_CODE
    GROUP BY code, description
    UNION ALL
    SELECT s.HCPCS_CODE as code, COALESCE(h.short_description, d.short_description) as description,
        round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
        SUM(s.TOTAL_CLAIMS) as total_claims,
        SUM(s.TOTAL_UNIQUE_BENEFICIARIES) as beneficiaries
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND sp.taxonomy_code LIKE '1223%'
    LEFT JOIN hcpcs_codes h ON h.code = s.HCPCS_CODE
    LEFT JOIN cdt_codes d ON d.code = s.HCPCS_CODE
    GROUP BY code, description
)
GROUP BY code, description
ORDER BY paid_millions DESC
LIMIT 25;


-- Query 8: D-codes vs non-D-codes split
-- Are dentists billing for non-dental procedures?
SELECT code_type, SUM(paid_millions) as paid_millions,
       SUM(total_claims) as total_claims, SUM(unique_codes) as unique_codes
FROM (
    SELECT
        CASE WHEN s.HCPCS_CODE LIKE 'D%' THEN 'D-codes (Dental)' ELSE 'Non-D-codes' END as code_type,
        round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
        SUM(s.TOTAL_CLAIMS) as total_claims,
        COUNT(DISTINCT s.HCPCS_CODE) as unique_codes
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND p.taxonomy_code LIKE '1223%'
    GROUP BY code_type
    UNION ALL
    SELECT
        CASE WHEN s.HCPCS_CODE LIKE 'D%' THEN 'D-codes (Dental)' ELSE 'Non-D-codes' END as code_type,
        round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
        SUM(s.TOTAL_CLAIMS) as total_claims,
        COUNT(DISTINCT s.HCPCS_CODE) as unique_codes
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND sp.taxonomy_code LIKE '1223%'
    GROUP BY code_type
)
GROUP BY code_type
ORDER BY paid_millions DESC;


-- =============================================================================
-- PART 3: TOP DENTAL BILLING ENTITIES
-- =============================================================================

-- Query 9: Top 25 billing entities that use dentist servicing providers
SELECT billing_npi, provider_name, city, entity_type,
       SUM(paid_millions) as paid_millions, SUM(total_claims) as total_claims,
       SUM(num_servicing_dentists) as num_servicing_dentists
FROM (
    SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi,
        COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) as provider_name,
        bp.city as city, bp.entity_type as entity_type,
        round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
        SUM(s.TOTAL_CLAIMS) as total_claims,
        COUNT(DISTINCT s.SERVICING_PROVIDER_NPI_NUM) as num_servicing_dentists
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND p.taxonomy_code LIKE '1223%'
    LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
    GROUP BY billing_npi, provider_name, city, entity_type
    UNION ALL
    SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi,
        COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) as provider_name,
        bp.city as city, bp.entity_type as entity_type,
        round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
        SUM(s.TOTAL_CLAIMS) as total_claims,
        COUNT(DISTINCT s.SERVICING_PROVIDER_NPI_NUM) as num_servicing_dentists
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND sp.taxonomy_code LIKE '1223%'
    LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
    GROUP BY billing_npi, provider_name, city, entity_type
)
GROUP BY billing_npi, provider_name, city, entity_type
ORDER BY paid_millions DESC
LIMIT 25;


-- Query 10: Top TX cities by dental Medicaid spending
SELECT city, SUM(paid_millions) as paid_millions,
       SUM(num_billing_entities) as num_billing_entities, SUM(num_dentists) as num_dentists
FROM (
    SELECT upper(bp.city) as city,
        round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
        COUNT(DISTINCT s.BILLING_PROVIDER_NPI_NUM) as num_billing_entities,
        COUNT(DISTINCT s.SERVICING_PROVIDER_NPI_NUM) as num_dentists
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND p.taxonomy_code LIKE '1223%'
    LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
    WHERE bp.city IS NOT NULL
    GROUP BY city
    UNION ALL
    SELECT upper(bp.city) as city,
        round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
        COUNT(DISTINCT s.BILLING_PROVIDER_NPI_NUM) as num_billing_entities,
        COUNT(DISTINCT s.SERVICING_PROVIDER_NPI_NUM) as num_dentists
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND sp.taxonomy_code LIKE '1223%'
    LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
    WHERE bp.city IS NOT NULL
    GROUP BY city
)
GROUP BY city
ORDER BY paid_millions DESC
LIMIT 20;


-- Query 11: Provider concentration — all billing entities ranked by dental spending
-- Used in application code to build cumulative % chart
SELECT billing_npi, SUM(total_paid) as total_paid
FROM (
    SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi, SUM(s.TOTAL_PAID) as total_paid
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND p.taxonomy_code LIKE '1223%'
    GROUP BY billing_npi
    UNION ALL
    SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi, SUM(s.TOTAL_PAID) as total_paid
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND sp.taxonomy_code LIKE '1223%'
    GROUP BY billing_npi
)
GROUP BY billing_npi
ORDER BY total_paid DESC;


-- =============================================================================
-- PART 4: OUT-OF-STATE SERVICING DENTISTS
-- =============================================================================

-- Query 12: Top billing entity + out-of-state dentist pairs
-- Expands on the Smile Magic / Planet Oral / Diamond One pattern
SELECT
    s.BILLING_PROVIDER_NPI_NUM as billing_npi,
    COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) as provider_name,
    bp.city as billing_city,
    sp.state as servicing_state,
    CONCAT(sp.last_name, ', ', sp.first_name) as dentist_name,
    round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
    SUM(s.TOTAL_CLAIMS) as total_claims
FROM texas_medicaid_spending s
JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
WHERE sp.taxonomy_code LIKE '1223%'
  AND sp.state NOT IN ('TX', '')
  AND sp.state IS NOT NULL
GROUP BY billing_npi, provider_name, billing_city, servicing_state, dentist_name
ORDER BY paid_millions DESC
LIMIT 30;


-- Query 12b: What HCPCS codes do out-of-state dentists bill for?
SELECT
    s.HCPCS_CODE as code,
    COALESCE(h.short_description, d.short_description) as description,
    round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
    SUM(s.TOTAL_CLAIMS) as total_claims,
    COUNT(DISTINCT s.SERVICING_PROVIDER_NPI_NUM) as num_dentists
FROM texas_medicaid_spending s
JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
LEFT JOIN hcpcs_codes h ON h.code = s.HCPCS_CODE
LEFT JOIN cdt_codes d ON d.code = s.HCPCS_CODE
WHERE sp.taxonomy_code LIKE '1223%'
  AND sp.state NOT IN ('TX', '')
  AND sp.state IS NOT NULL
GROUP BY code, description
ORDER BY paid_millions DESC
LIMIT 20;


-- Query 12c: Top 10 out-of-state dentists — code-level detail
-- Shows exactly what each high-earning OOS dentist bills for and through which entities
SELECT
    CONCAT(sp.last_name, ', ', sp.first_name) as dentist_name,
    sp.state as registered_state,
    sp.city as registered_city,
    s.HCPCS_CODE as code,
    round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
    SUM(s.TOTAL_CLAIMS) as total_claims,
    COUNT(DISTINCT s.BILLING_PROVIDER_NPI_NUM) as billing_entities
FROM texas_medicaid_spending s
JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
WHERE sp.taxonomy_code LIKE '1223%'
  AND sp.state NOT IN ('TX', '')
  AND sp.state IS NOT NULL
  AND s.SERVICING_PROVIDER_NPI_NUM IN (
      SELECT s2.SERVICING_PROVIDER_NPI_NUM
      FROM texas_medicaid_spending s2
      JOIN all_servicing_providers sp2 ON sp2.NPI = toUInt64OrZero(s2.SERVICING_PROVIDER_NPI_NUM)
      WHERE sp2.taxonomy_code LIKE '1223%'
        AND sp2.state NOT IN ('TX', '') AND sp2.state IS NOT NULL
      GROUP BY s2.SERVICING_PROVIDER_NPI_NUM
      ORDER BY SUM(s2.TOTAL_PAID) DESC
      LIMIT 10
  )
GROUP BY dentist_name, registered_state, registered_city, code
ORDER BY dentist_name, paid_millions DESC;


-- Query 13: Billing entities by % of out-of-state servicing dentists
-- Flags entities where >50% of servicing dentists are registered out of state
WITH dental_claims AS (
    SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi,
           s.SERVICING_PROVIDER_NPI_NUM as servicing_npi,
           s.TOTAL_PAID, s.TOTAL_CLAIMS
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND p.taxonomy_code LIKE '1223%'
    UNION ALL
    SELECT s.BILLING_PROVIDER_NPI_NUM, s.SERVICING_PROVIDER_NPI_NUM,
           s.TOTAL_PAID, s.TOTAL_CLAIMS
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND sp.taxonomy_code LIKE '1223%'
),
billing_totals AS (
    SELECT billing_npi, SUM(TOTAL_PAID) as total_paid,
           COUNT(DISTINCT servicing_npi) as total_dentists
    FROM dental_claims GROUP BY billing_npi
    HAVING total_paid >= 1000000
),
oos_counts AS (
    SELECT dc.billing_npi,
           COUNT(DISTINCT dc.servicing_npi) as oos_dentists,
           SUM(dc.TOTAL_PAID) as oos_paid
    FROM dental_claims dc
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(dc.servicing_npi)
    WHERE sp.state NOT IN ('TX', '') AND sp.state IS NOT NULL
    GROUP BY dc.billing_npi
)
SELECT bt.billing_npi,
    COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) as provider_name,
    bp.city as city,
    round(bt.total_paid / 1e6, 2) as total_paid_m,
    bt.total_dentists,
    COALESCE(oc.oos_dentists, 0) as oos_dentists,
    round(COALESCE(oc.oos_paid, 0) / 1e6, 2) as oos_paid_m,
    round(COALESCE(oc.oos_dentists, 0) / bt.total_dentists * 100, 1) as pct_oos_dentists
FROM billing_totals bt
LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(bt.billing_npi)
LEFT JOIN oos_counts oc ON oc.billing_npi = bt.billing_npi
WHERE COALESCE(oc.oos_dentists, 0) > 0
ORDER BY pct_oos_dentists DESC
LIMIT 25;


-- =============================================================================
-- PART 5: ANOMALIES & FRAUD SIGNALS
-- =============================================================================

-- Query 14: Per-beneficiary spending outliers
-- Dental billing entities with unusually high $/patient
-- Note: inner aliases use sub_ prefix to avoid ClickHouse ILLEGAL_AGGREGATION
-- (ClickHouse detects SUM(total_paid) as nested aggregate if inner alias matches)
SELECT billing_npi, provider_name, city,
       SUM(sub_paid) as total_paid, SUM(sub_claims) as total_claims,
       SUM(sub_benes) as total_benes,
       round(SUM(sub_paid) / SUM(sub_benes), 2) as paid_per_bene,
       round(SUM(sub_claims) / SUM(sub_benes), 2) as claims_per_bene
FROM (
    SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi,
        COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) as provider_name,
        bp.city as city,
        SUM(s.TOTAL_PAID) as sub_paid, SUM(s.TOTAL_CLAIMS) as sub_claims,
        SUM(s.TOTAL_UNIQUE_BENEFICIARIES) as sub_benes
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND p.taxonomy_code LIKE '1223%'
    LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
    GROUP BY billing_npi, provider_name, city
    UNION ALL
    SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi,
        COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) as provider_name,
        bp.city as city,
        SUM(s.TOTAL_PAID) as sub_paid, SUM(s.TOTAL_CLAIMS) as sub_claims,
        SUM(s.TOTAL_UNIQUE_BENEFICIARIES) as sub_benes
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND sp.taxonomy_code LIKE '1223%'
    LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
    GROUP BY billing_npi, provider_name, city
)
GROUP BY billing_npi, provider_name, city
HAVING SUM(sub_paid) >= 500000
ORDER BY paid_per_bene DESC
LIMIT 25;


-- Query 15: Year-over-year growth outliers (>200% growth)
WITH dental_yearly AS (
    SELECT billing_npi, year, SUM(annual_paid) as annual_paid
    FROM (
        SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi,
            substring(s.CLAIM_FROM_MONTH, 1, 4) as year,
            SUM(s.TOTAL_PAID) as annual_paid
        FROM texas_medicaid_spending s
        JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
            AND p.taxonomy_code LIKE '1223%'
        GROUP BY billing_npi, year
        UNION ALL
        SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi,
            substring(s.CLAIM_FROM_MONTH, 1, 4) as year,
            SUM(s.TOTAL_PAID) as annual_paid
        FROM texas_medicaid_spending s
        JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
            AND sp.taxonomy_code LIKE '1223%'
        GROUP BY billing_npi, year
    )
    GROUP BY billing_npi, year
)
SELECT y2.billing_npi,
    COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) as provider_name,
    bp.city as city,
    y1.year as prior_year,
    round(y1.annual_paid / 1e6, 2) as prior_paid_m,
    y2.year as growth_year,
    round(y2.annual_paid / 1e6, 2) as growth_paid_m,
    round((y2.annual_paid - y1.annual_paid) / y1.annual_paid * 100, 1) as yoy_growth_pct
FROM dental_yearly y2
JOIN dental_yearly y1 ON y1.billing_npi = y2.billing_npi
    AND toUInt16(y1.year) = toUInt16(y2.year) - 1
LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(y2.billing_npi)
WHERE y1.annual_paid >= 100000
  AND y2.annual_paid >= 500000
  AND (y2.annual_paid - y1.annual_paid) / y1.annual_paid > 2.0
ORDER BY yoy_growth_pct DESC
LIMIT 20;


-- Query 16: Procedure concentration — providers billing >80% on a single code
WITH provider_codes AS (
    SELECT billing_npi, code, SUM(code_paid) as code_paid
    FROM (
        SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi, s.HCPCS_CODE as code,
            SUM(s.TOTAL_PAID) as code_paid
        FROM texas_medicaid_spending s
        JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
            AND p.taxonomy_code LIKE '1223%'
        GROUP BY billing_npi, code
        UNION ALL
        SELECT s.BILLING_PROVIDER_NPI_NUM as billing_npi, s.HCPCS_CODE as code,
            SUM(s.TOTAL_PAID) as code_paid
        FROM texas_medicaid_spending s
        JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
            AND sp.taxonomy_code LIKE '1223%'
        GROUP BY billing_npi, code
    )
    GROUP BY billing_npi, code
),
provider_totals AS (
    SELECT billing_npi, SUM(code_paid) as total_paid
    FROM provider_codes GROUP BY billing_npi
    HAVING total_paid >= 500000
),
top_code AS (
    SELECT pc.billing_npi,
        argMax(pc.code, pc.code_paid) as top_code,
        MAX(pc.code_paid) as top_code_paid
    FROM provider_codes pc
    JOIN provider_totals pt ON pt.billing_npi = pc.billing_npi
    GROUP BY pc.billing_npi
)
SELECT tc.billing_npi,
    COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) as provider_name,
    bp.city as city,
    round(pt.total_paid / 1e6, 2) as total_paid_m,
    tc.top_code,
    round(tc.top_code_paid / pt.total_paid * 100, 1) as top_code_pct
FROM top_code tc
JOIN provider_totals pt ON pt.billing_npi = tc.billing_npi
LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(tc.billing_npi)
WHERE tc.top_code_paid / pt.total_paid > 0.80
ORDER BY total_paid_m DESC
LIMIT 20;


-- Query 17: Solo dental practitioners billing >$1M/year
SELECT
    s.BILLING_PROVIDER_NPI_NUM as npi,
    CONCAT(bp.last_name, ', ', bp.first_name) as provider_name,
    bp.city as city,
    bp.taxonomy_code as taxonomy,
    substring(s.CLAIM_FROM_MONTH, 1, 4) as year,
    round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
    SUM(s.TOTAL_CLAIMS) as total_claims,
    SUM(s.TOTAL_UNIQUE_BENEFICIARIES) as beneficiaries
FROM texas_medicaid_spending s
JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
WHERE bp.entity_type = 1
  AND s.BILLING_PROVIDER_NPI_NUM = s.SERVICING_PROVIDER_NPI_NUM
  AND bp.taxonomy_code LIKE '1223%'
GROUP BY npi, provider_name, city, taxonomy, year
HAVING paid_millions >= 1.0
ORDER BY paid_millions DESC;


-- =============================================================================
-- PART 6: FULLDIVIDENDS-STYLE FRAUD SIGNALS
-- =============================================================================

-- Query 19: Price per claim vs TX median by code
-- For each dental HCPCS/CDT code, compute the median $/claim across all dental
-- billing entities in TX, then flag providers billing 3x+ above that median.
-- Inspired by: fulldividends finding CPT 99199 billed at 1,400x national median.
WITH code_stats AS (
    -- TX-wide median avg $/claim per code (across all dental billing entities)
    SELECT
        code,
        quantile(0.5)(avg_per_claim) AS tx_median_per_claim,
        COUNT(*) AS num_providers
    FROM (
        SELECT billing_npi, code, SUM(code_paid) / SUM(code_claims) AS avg_per_claim
        FROM (
            SELECT s.BILLING_PROVIDER_NPI_NUM AS billing_npi, s.HCPCS_CODE AS code,
                SUM(s.TOTAL_PAID) AS code_paid, SUM(s.TOTAL_CLAIMS) AS code_claims
            FROM texas_medicaid_spending s
            JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
                AND p.taxonomy_code LIKE '1223%'
            GROUP BY billing_npi, code
            UNION ALL
            SELECT s.BILLING_PROVIDER_NPI_NUM AS billing_npi, s.HCPCS_CODE AS code,
                SUM(s.TOTAL_PAID) AS code_paid, SUM(s.TOTAL_CLAIMS) AS code_claims
            FROM texas_medicaid_spending s
            JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
                AND sp.taxonomy_code LIKE '1223%'
            GROUP BY billing_npi, code
        )
        GROUP BY billing_npi, code
        HAVING code_claims >= 5
    )
    GROUP BY code
    HAVING num_providers >= 5
),
provider_rates AS (
    -- Each billing entity's avg $/claim per code
    SELECT billing_npi, code, SUM(code_paid) AS total_paid, SUM(code_claims) AS total_claims,
           SUM(code_paid) / SUM(code_claims) AS avg_per_claim
    FROM (
        SELECT s.BILLING_PROVIDER_NPI_NUM AS billing_npi, s.HCPCS_CODE AS code,
            SUM(s.TOTAL_PAID) AS code_paid, SUM(s.TOTAL_CLAIMS) AS code_claims
        FROM texas_medicaid_spending s
        JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
            AND p.taxonomy_code LIKE '1223%'
        GROUP BY billing_npi, code
        UNION ALL
        SELECT s.BILLING_PROVIDER_NPI_NUM AS billing_npi, s.HCPCS_CODE AS code,
            SUM(s.TOTAL_PAID) AS code_paid, SUM(s.TOTAL_CLAIMS) AS code_claims
        FROM texas_medicaid_spending s
        JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
            AND sp.taxonomy_code LIKE '1223%'
        GROUP BY billing_npi, code
    )
    GROUP BY billing_npi, code
    HAVING total_claims >= 20
)
SELECT
    pr.billing_npi,
    COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) AS provider_name,
    bp.city,
    pr.code,
    COALESCE(h.short_description, d.short_description) AS description,
    round(pr.avg_per_claim, 2) AS provider_avg_per_claim,
    round(cs.tx_median_per_claim, 2) AS tx_median_per_claim,
    round(pr.avg_per_claim / cs.tx_median_per_claim, 1) AS ratio_to_median,
    pr.total_claims,
    round(pr.total_paid / 1e3, 1) AS total_paid_k
FROM provider_rates pr
JOIN code_stats cs ON cs.code = pr.code
LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(pr.billing_npi)
LEFT JOIN hcpcs_codes h ON h.code = pr.code
LEFT JOIN cdt_codes d ON d.code = pr.code
WHERE pr.avg_per_claim / cs.tx_median_per_claim >= 3.0
  AND pr.total_paid >= 5000
ORDER BY ratio_to_median DESC
LIMIT 30;


-- Query 20: Monthly billing spike detection
-- For each dental billing entity, find the largest single-month jump in billing.
-- Flags providers with a month where billing is 5x+ the prior month.
-- Inspired by: fulldividends flagging Rushik Patel for a 25x billing spike in one month.
WITH monthly_dental AS (
    SELECT billing_npi, month, SUM(monthly_paid) AS monthly_paid
    FROM (
        SELECT s.BILLING_PROVIDER_NPI_NUM AS billing_npi,
            s.CLAIM_FROM_MONTH AS month,
            SUM(s.TOTAL_PAID) AS monthly_paid
        FROM texas_medicaid_spending s
        JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
            AND p.taxonomy_code LIKE '1223%'
        GROUP BY billing_npi, month
        UNION ALL
        SELECT s.BILLING_PROVIDER_NPI_NUM AS billing_npi,
            s.CLAIM_FROM_MONTH AS month,
            SUM(s.TOTAL_PAID) AS monthly_paid
        FROM texas_medicaid_spending s
        JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
            AND sp.taxonomy_code LIKE '1223%'
        GROUP BY billing_npi, month
    )
    GROUP BY billing_npi, month
),
with_prev AS (
    -- Join each month to the prior month for the same provider
    SELECT
        m.billing_npi, m.month, m.monthly_paid,
        p.monthly_paid AS prev_month_paid
    FROM monthly_dental m
    JOIN monthly_dental p ON p.billing_npi = m.billing_npi
        AND p.month = formatDateTime(addMonths(toDate(concat(m.month, '-01')), -1), '%Y-%m')
),
spike_stats AS (
    SELECT
        billing_npi,
        argMax(month, monthly_paid / prev_month_paid) AS max_spike_month,
        MAX(monthly_paid / prev_month_paid) AS max_spike_ratio,
        argMax(monthly_paid, monthly_paid / prev_month_paid) AS spike_month_paid,
        argMax(prev_month_paid, monthly_paid / prev_month_paid) AS prior_month_paid
    FROM with_prev
    WHERE prev_month_paid > 1000  -- ignore tiny base amounts
    GROUP BY billing_npi
    HAVING max_spike_ratio >= 5.0
),
provider_totals AS (
    SELECT billing_npi, SUM(monthly_paid) AS total_paid
    FROM monthly_dental
    GROUP BY billing_npi
)
SELECT
    ss.billing_npi,
    COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) AS provider_name,
    bp.city,
    round(pt.total_paid / 1e6, 2) AS total_paid_m,
    ss.max_spike_month,
    round(ss.max_spike_ratio, 1) AS max_spike_ratio,
    round(ss.prior_month_paid / 1e3, 1) AS prior_month_k,
    round(ss.spike_month_paid / 1e3, 1) AS spike_month_k
FROM spike_stats ss
JOIN provider_totals pt ON pt.billing_npi = ss.billing_npi
LEFT JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(ss.billing_npi)
WHERE pt.total_paid >= 100000
ORDER BY max_spike_ratio DESC
LIMIT 25;


-- =============================================================================
-- PART 7: COMPOSITE FRAUD SCORE
-- =============================================================================
-- Combines 4 signals into a 0-100 score per billing entity.
-- Run this in Python (see notebook) to merge with earlier DataFrames.
--
-- Signals (each scored 0-25):
--   1. Procedure concentration: top_code_pct → score = min(pct, 100) / 100 * 25
--   2. Claims per beneficiary: ratio vs TX median → score = min(ratio / 4, 1) * 25
--   3. Max billing spike: MoM ratio → score = min(ratio / 20, 1) * 25
--   4. Max price per claim: ratio vs code median → score = min(ratio / 10, 1) * 25
-- =============================================================================

-- Query 21a: Base dental totals per billing entity (no LIMIT — for scoring all providers)
SELECT billing_npi, SUM(total_paid) AS total_paid, SUM(total_claims) AS total_claims,
       SUM(total_benes) AS total_benes
FROM (
    SELECT s.BILLING_PROVIDER_NPI_NUM AS billing_npi,
        SUM(s.TOTAL_PAID) AS total_paid, SUM(s.TOTAL_CLAIMS) AS total_claims,
        SUM(s.TOTAL_UNIQUE_BENEFICIARIES) AS total_benes
    FROM texas_medicaid_spending s
    JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND p.taxonomy_code LIKE '1223%'
    GROUP BY billing_npi
    UNION ALL
    SELECT s.BILLING_PROVIDER_NPI_NUM AS billing_npi,
        SUM(s.TOTAL_PAID) AS total_paid, SUM(s.TOTAL_CLAIMS) AS total_claims,
        SUM(s.TOTAL_UNIQUE_BENEFICIARIES) AS total_benes
    FROM texas_medicaid_spending s
    JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
        AND sp.taxonomy_code LIKE '1223%'
    GROUP BY billing_npi
)
GROUP BY billing_npi
HAVING total_paid >= 100000;

-- Query 18: Deactivated-NPI dentists still appearing as servicing providers
SELECT
    s.SERVICING_PROVIDER_NPI_NUM as npi,
    CONCAT(p.last_name, ', ', p.first_name) as dentist_name,
    p.city as city,
    p.deactivation_date as deactivated,
    MIN(s.CLAIM_FROM_MONTH) as first_claim,
    MAX(s.CLAIM_FROM_MONTH) as last_claim,
    round(SUM(s.TOTAL_PAID) / 1e6, 2) as paid_millions,
    SUM(s.TOTAL_CLAIMS) as total_claims
FROM texas_medicaid_spending s
JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
WHERE p.taxonomy_code LIKE '1223%'
  AND p.deactivation_date IS NOT NULL
  AND p.deactivation_date != ''
GROUP BY npi, dentist_name, city, deactivated
ORDER BY paid_millions DESC
LIMIT 20;
