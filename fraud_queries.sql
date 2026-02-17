-- =============================================================================
-- TEXAS MEDICAID FRAUD DETECTION QUERIES
-- =============================================================================
-- Database: medicaid_tx (ClickHouse)
-- Connect with: clickhouse client -d medicaid_tx
--
-- Tables:
--   texas_medicaid_spending  (11.3M rows) - claims by provider + code + month
--   texas_providers          (581K rows)  - TX billing providers from NPPES
--   all_servicing_providers  (12.4K rows) - out-of-state servicing providers
--   hcpcs_codes              (9K rows)    - procedure code descriptions
-- =============================================================================


-- =============================================================================
-- QUERY 1: BILLING SPIKE DETECTION
-- =============================================================================
-- PURPOSE: Detect sudden, dramatic increases in a provider's monthly billing.
--
-- HOW IT WORKS:
--   For each provider + HCPCS code combination, we calculate a rolling 6-month
--   average of their spending. Then we flag any month where spending exceeds
--   300% (3x) of that trailing average.
--
-- WHY IT MATTERS:
--   This is the exact pattern that would have caught the Minnesota autism fraud
--   early. In that case, providers went from billing ~$10K/month to $2M/month
--   overnight. Legitimate provider growth is gradual; fraud often appears as a
--   sudden step-change.
--
-- THRESHOLDS (adjust as needed):
--   - TOTAL_PAID > 10000: Only consider months with meaningful billing
--   - prior_months >= 3: Need at least 3 months of history to compare against
--   - paid > trailing_avg * 3: Flag 300%+ spikes (change to 2 for 200%)
--   - paid > 50000: Only flag spikes with significant dollar amounts
-- =============================================================================

WITH monthly_stats AS (
    SELECT
        BILLING_PROVIDER_NPI_NUM as npi,
        HCPCS_CODE as code,
        CLAIM_FROM_MONTH as month,
        TOTAL_PAID as paid,
        -- Rolling average of the PREVIOUS 6 months (excluding current month)
        avg(TOTAL_PAID) OVER (
            PARTITION BY BILLING_PROVIDER_NPI_NUM, HCPCS_CODE
            ORDER BY CLAIM_FROM_MONTH
            ROWS BETWEEN 6 PRECEDING AND 1 PRECEDING
        ) as trailing_avg,
        -- Count of prior months available (need at least 3 for meaningful comparison)
        count(*) OVER (
            PARTITION BY BILLING_PROVIDER_NPI_NUM, HCPCS_CODE
            ORDER BY CLAIM_FROM_MONTH
            ROWS BETWEEN 6 PRECEDING AND 1 PRECEDING
        ) as prior_months
    FROM texas_medicaid_spending
    WHERE TOTAL_PAID > 10000
)
SELECT
    ms.npi,
    COALESCE(p.org_name, CONCAT(p.last_name, ', ', p.first_name)) as provider_name,
    p.city,
    ms.code,
    COALESCE(h.short_description, '') as code_desc,
    ms.month,
    round(ms.paid, 2) as spike_amount,
    round(ms.trailing_avg, 2) as trailing_6mo_avg,
    round(ms.paid / ms.trailing_avg * 100, 0) as pct_of_avg
FROM monthly_stats ms
LEFT JOIN texas_providers p ON p.NPI = toUInt64OrZero(ms.npi)
LEFT JOIN hcpcs_codes h ON h.code = ms.code
WHERE ms.prior_months >= 3
  AND ms.trailing_avg > 0
  AND ms.paid > ms.trailing_avg * 3  -- >300% of trailing average
  AND ms.paid > 50000                -- significant dollar amount
ORDER BY ms.paid / ms.trailing_avg DESC
LIMIT 50
FORMAT PrettyCompact;


-- =============================================================================
-- QUERY 2: OUTLIER PROVIDERS (PER-BENEFICIARY SPENDING)
-- =============================================================================
-- PURPOSE: Find providers charging dramatically more per patient than their peers
--          for the same procedure code.
--
-- HOW IT WORKS:
--   1. For each provider + HCPCS code, calculate total_paid / total_beneficiaries
--   2. For each HCPCS code, find the MEDIAN per-beneficiary amount across all
--      TX providers
--   3. Flag providers where their per-beneficiary amount exceeds 5x the median
--
-- WHY IT MATTERS:
--   If most providers bill $200/patient for code X, but one provider bills
--   $5,000/patient, they may be:
--     - Upcoding (billing for more expensive versions of the service)
--     - Performing unnecessary services
--     - Billing for services not rendered
--     - Treating a genuinely sicker population (requires investigation)
--
-- THRESHOLDS:
--   - total_benes >= 10: Minimum patient count (avoid low-volume noise)
--   - total_paid >= 50000: Minimum billing amount
--   - num_providers >= 5: Need enough peers for meaningful median
--   - paid_per_bene > median * 5: Flag 5x+ outliers
--   - total_paid > 500000: Only flag significant dollar amounts
-- =============================================================================

WITH code_stats AS (
    SELECT
        HCPCS_CODE,
        BILLING_PROVIDER_NPI_NUM as npi,
        SUM(TOTAL_PAID) as total_paid,
        SUM(TOTAL_UNIQUE_BENEFICIARIES) as total_benes,
        SUM(TOTAL_PAID) / SUM(TOTAL_UNIQUE_BENEFICIARIES) as paid_per_bene
    FROM texas_medicaid_spending
    GROUP BY HCPCS_CODE, BILLING_PROVIDER_NPI_NUM
    HAVING total_benes >= 10 AND total_paid >= 50000
),
code_medians AS (
    SELECT
        HCPCS_CODE,
        median(paid_per_bene) as median_per_bene,
        count(*) as num_providers
    FROM code_stats
    GROUP BY HCPCS_CODE
    HAVING num_providers >= 5
)
SELECT
    cs.npi,
    COALESCE(p.org_name, CONCAT(p.last_name, ', ', p.first_name)) as provider_name,
    p.city,
    cs.HCPCS_CODE as code,
    COALESCE(h.short_description, '') as code_desc,
    round(cs.total_paid, 2) as total_paid,
    cs.total_benes,
    round(cs.paid_per_bene, 2) as paid_per_bene,
    round(cm.median_per_bene, 2) as median_per_bene,
    round(cs.paid_per_bene / cm.median_per_bene, 1) as ratio_to_median,
    cm.num_providers as peers
FROM code_stats cs
JOIN code_medians cm ON cs.HCPCS_CODE = cm.HCPCS_CODE
LEFT JOIN texas_providers p ON p.NPI = toUInt64OrZero(cs.npi)
LEFT JOIN hcpcs_codes h ON h.code = cs.HCPCS_CODE
WHERE cs.paid_per_bene > cm.median_per_bene * 5
  AND cs.total_paid > 500000
ORDER BY cs.total_paid DESC
LIMIT 50
FORMAT PrettyCompact;


-- =============================================================================
-- QUERY 3: PROCEDURE CONCENTRATION
-- =============================================================================
-- PURPOSE: Find providers where >80% of their total Medicaid billing comes from
--          a single HCPCS code. This identifies "one-trick" billing patterns.
--
-- HOW IT WORKS:
--   1. Calculate each provider's total Medicaid billing across all codes
--   2. Calculate each provider's billing per individual HCPCS code
--   3. Flag providers where one code is >80% of their total
--
-- WHY IT MATTERS:
--   Legitimate medical practices typically bill a variety of codes reflecting
--   diverse patient needs. A provider that bills 95%+ from one single code
--   (especially a high-value code) may be:
--     - A billing mill focused on one profitable service
--     - Upcoding everything to one high-paying code
--     - Running a legitimate specialized service (home health, lab) — but
--       the extreme concentration still warrants review
--
-- KEY CODES TO WATCH:
--   - S5125: Attendant care (home health aides) — by far the most concentrated
--   - T1000: Private duty nursing
--   - T1015: Clinic services (FQHC billing)
--   - H2017: Psychosocial rehabilitation
--
-- THRESHOLD: grand_total >= 1,000,000 (only providers billing >$1M total)
-- =============================================================================

WITH provider_totals AS (
    SELECT
        BILLING_PROVIDER_NPI_NUM as npi,
        SUM(TOTAL_PAID) as grand_total
    FROM texas_medicaid_spending
    GROUP BY npi
    HAVING grand_total >= 1000000
),
provider_code_totals AS (
    SELECT
        s.BILLING_PROVIDER_NPI_NUM as npi,
        s.HCPCS_CODE as code,
        SUM(s.TOTAL_PAID) as code_total,
        pt.grand_total
    FROM texas_medicaid_spending s
    JOIN provider_totals pt ON s.BILLING_PROVIDER_NPI_NUM = pt.npi
    GROUP BY s.BILLING_PROVIDER_NPI_NUM, s.HCPCS_CODE, pt.grand_total
)
SELECT
    pct.npi,
    COALESCE(p.org_name, CONCAT(p.last_name, ', ', p.first_name)) as provider_name,
    p.city,
    pct.code,
    COALESCE(h.short_description, '') as code_desc,
    round(pct.code_total, 2) as code_total,
    round(pct.grand_total, 2) as grand_total,
    round(pct.code_total / pct.grand_total * 100, 1) as pct_of_total
FROM provider_code_totals pct
LEFT JOIN texas_providers p ON p.NPI = toUInt64OrZero(pct.npi)
LEFT JOIN hcpcs_codes h ON h.code = pct.code
WHERE pct.code_total / pct.grand_total > 0.80
ORDER BY pct.code_total DESC
LIMIT 50
FORMAT PrettyCompact;


-- =============================================================================
-- QUERY 4: VOLUME ANOMALIES (CLAIMS-PER-BENEFICIARY RATIO)
-- =============================================================================
-- PURPOSE: Find providers submitting abnormally high numbers of claims per
--          patient compared to their peers for the same procedure code.
--
-- HOW IT WORKS:
--   1. For each provider + HCPCS code, calculate claims / beneficiaries
--   2. Find the median claims-per-beneficiary across all providers for that code
--   3. Flag providers with 5x+ the median ratio
--
-- WHY IT MATTERS:
--   If most providers submit 3 claims per patient for code X, but one provider
--   submits 30 claims per patient, they may be:
--     - Phantom billing (billing for services not rendered)
--     - Unbundling (splitting one service into many claims)
--     - Over-servicing (providing unnecessary frequency of service)
--     - Billing for the same service repeatedly
--
-- EXAMPLE: H2016 (Comprehensive Community Support) — median is ~5 claims/bene,
--   but some providers have 25-30 claims/bene, which is 6x the median.
-- =============================================================================

WITH provider_code_stats AS (
    SELECT
        BILLING_PROVIDER_NPI_NUM as npi,
        HCPCS_CODE as code,
        SUM(TOTAL_CLAIMS) as total_claims,
        SUM(TOTAL_UNIQUE_BENEFICIARIES) as total_benes,
        SUM(TOTAL_CLAIMS) / SUM(TOTAL_UNIQUE_BENEFICIARIES) as claims_per_bene,
        SUM(TOTAL_PAID) as total_paid
    FROM texas_medicaid_spending
    GROUP BY npi, code
    HAVING total_benes >= 20 AND total_paid >= 100000
),
code_benchmarks AS (
    SELECT
        code,
        median(claims_per_bene) as median_cpb,
        quantile(0.9)(claims_per_bene) as p90_cpb,
        count(*) as num_providers
    FROM provider_code_stats
    GROUP BY code
    HAVING num_providers >= 10
)
SELECT
    pcs.npi,
    COALESCE(p.org_name, CONCAT(p.last_name, ', ', p.first_name)) as provider_name,
    p.city,
    pcs.code,
    COALESCE(h.short_description, '') as code_desc,
    round(pcs.total_paid, 2) as total_paid,
    pcs.total_benes,
    pcs.total_claims,
    round(pcs.claims_per_bene, 1) as claims_per_bene,
    round(cb.median_cpb, 1) as median_cpb,
    round(pcs.claims_per_bene / cb.median_cpb, 1) as ratio_to_median
FROM provider_code_stats pcs
JOIN code_benchmarks cb ON pcs.code = cb.code
LEFT JOIN texas_providers p ON p.NPI = toUInt64OrZero(pcs.npi)
LEFT JOIN hcpcs_codes h ON h.code = pcs.code
WHERE pcs.claims_per_bene > cb.median_cpb * 5
  AND pcs.total_paid > 500000
ORDER BY pcs.total_paid DESC
LIMIT 50
FORMAT PrettyCompact;


-- =============================================================================
-- QUERY 5: YEAR-OVER-YEAR EXPLOSIVE GROWTH
-- =============================================================================
-- PURPOSE: Find providers whose annual Medicaid billing more than doubled
--          (>100% growth) for 2+ consecutive years.
--
-- HOW IT WORKS:
--   1. Aggregate spending by provider + year
--   2. Calculate YoY growth percentage for each transition
--   3. Flag providers with >100% growth in 2+ consecutive year-pairs
--
-- WHY IT MATTERS:
--   Sustained explosive growth (doubling every year) is rare for legitimate
--   medical practices. It can indicate:
--     - Rapidly scaling fraud scheme (billing mill ramping up)
--     - Abusive billing practices that haven't been caught yet
--     - Legitimate but aggressive expansion (FQHC getting new contracts)
--   Combined with other signals (procedure concentration, outlier spending),
--   sustained growth is a strong indicator of potential fraud.
--
-- HIGH-RISK CATEGORIES (by taxonomy code):
--   - 251E00000X: Home health aide agencies
--   - 251J00000X: Home health agencies
--   - 291U00000X: Clinical labs
--   - 323P00000X: Residential treatment facilities
-- =============================================================================

WITH yearly AS (
    SELECT
        BILLING_PROVIDER_NPI_NUM as npi,
        substring(CLAIM_FROM_MONTH, 1, 4) as yr,
        SUM(TOTAL_PAID) as annual_paid,
        SUM(TOTAL_CLAIMS) as annual_claims
    FROM texas_medicaid_spending
    GROUP BY npi, yr
    HAVING annual_paid >= 100000
),
yoy AS (
    SELECT
        y1.npi,
        y1.yr as year1,
        y2.yr as year2,
        y1.annual_paid as paid_y1,
        y2.annual_paid as paid_y2,
        (y2.annual_paid - y1.annual_paid) / y1.annual_paid * 100 as growth_pct
    FROM yearly y1
    JOIN yearly y2 ON y1.npi = y2.npi
        AND CAST(y2.yr AS Int32) = CAST(y1.yr AS Int32) + 1
    WHERE y1.annual_paid > 0
),
sustained_growth AS (
    SELECT
        npi,
        count(*) as growth_years,
        min(growth_pct) as min_growth,
        max(growth_pct) as max_growth,
        avg(growth_pct) as avg_growth,
        max(paid_y2) as latest_paid
    FROM yoy
    WHERE growth_pct > 100
    GROUP BY npi
    HAVING growth_years >= 2
)
SELECT
    sg.npi,
    COALESCE(p.org_name, CONCAT(p.last_name, ', ', p.first_name)) as provider_name,
    p.city,
    p.taxonomy_code,
    sg.growth_years as consecutive_100pct_growth_years,
    round(sg.avg_growth, 0) as avg_growth_pct,
    round(sg.min_growth, 0) as min_growth_pct,
    round(sg.max_growth, 0) as max_growth_pct,
    round(sg.latest_paid, 2) as latest_annual_paid
FROM sustained_growth sg
LEFT JOIN texas_providers p ON p.NPI = toUInt64OrZero(sg.npi)
ORDER BY sg.latest_paid DESC
LIMIT 50
FORMAT PrettyCompact;


-- =============================================================================
-- QUERY 6: GHOST CLINIC / BILLING MILL DETECTION
-- =============================================================================
-- PURPOSE: Find billing entities with an unusually high number of different
--          servicing providers. A small clinic with 50+ doctors billing through
--          it is suspicious.
--
-- HOW IT WORKS:
--   1. For each billing NPI, count the distinct servicing provider NPIs
--      (excluding self-billing where billing NPI = servicing NPI)
--   2. Join with provider info to see entity type (individual vs organization)
--   3. Sort by servicing provider count
--
-- WHY IT MATTERS:
--   In "ghost clinic" or "billing mill" fraud:
--     - A single billing NPI is set up (often at a strip mall or virtual office)
--     - Dozens of provider NPIs bill through it (some may be stolen)
--     - The servicing providers may not even know their NPI is being used
--     - The billing entity collects payments and disappears
--
-- WHAT TO LOOK FOR:
--   - Individual providers (entity_type=1) with many servicing NPIs: very suspicious
--   - Small organizations with 100+ servicing providers: investigate
--   - Large hospital systems with 500+ servicing providers: usually legitimate
--   - Low number of distinct HCPCS codes + high servicing count = red flag
--     (a real multi-specialty group would bill many different codes)
-- =============================================================================

WITH billing_stats AS (
    SELECT
        BILLING_PROVIDER_NPI_NUM as billing_npi,
        count(DISTINCT SERVICING_PROVIDER_NPI_NUM) as num_servicing_providers,
        SUM(TOTAL_PAID) as total_paid,
        SUM(TOTAL_CLAIMS) as total_claims,
        count(DISTINCT HCPCS_CODE) as num_codes
    FROM texas_medicaid_spending
    WHERE SERVICING_PROVIDER_NPI_NUM IS NOT NULL
      AND SERVICING_PROVIDER_NPI_NUM != BILLING_PROVIDER_NPI_NUM
    GROUP BY billing_npi
    HAVING num_servicing_providers >= 30
)
SELECT
    bs.billing_npi,
    COALESCE(p.org_name, CONCAT(p.last_name, ', ', p.first_name)) as provider_name,
    p.entity_type,
    CASE p.entity_type WHEN 1 THEN 'Individual' WHEN 2 THEN 'Organization' ELSE 'Unknown' END as entity_desc,
    p.city,
    p.taxonomy_code,
    bs.num_servicing_providers,
    bs.num_codes,
    round(bs.total_paid, 2) as total_paid,
    bs.total_claims
FROM billing_stats bs
LEFT JOIN texas_providers p ON p.NPI = toUInt64OrZero(bs.billing_npi)
ORDER BY bs.num_servicing_providers DESC
LIMIT 50
FORMAT PrettyCompact;


-- =============================================================================
-- QUERY 7: "IMPOSSIBLE DISTANCE" DETECTION
-- =============================================================================
-- PURPOSE: Find billing-servicing provider pairs where the servicing provider
--          is registered in a different state than the Texas billing entity.
--
-- HOW IT WORKS:
--   1. Join spending data with billing provider info (TX) and servicing
--      provider info (from the all_servicing_providers table)
--   2. Filter to pairs where the servicing provider's registered state != TX
--   3. Aggregate by billing-servicing pair
--
-- WHY IT MATTERS:
--   If a billing entity in Houston has a servicing provider registered in
--   Las Vegas or New York, the provider would have to physically travel to
--   Texas to see patients (for in-person services). While telehealth and
--   locum tenens exist, patterns like:
--     - Multiple dental practices using out-of-state dentists from CA, NV, AZ
--     - Hospital billing through physicians registered in distant states
--   ...suggest potential:
--     - Itinerant provider fraud (traveling dentist billing mills)
--     - Stolen NPI fraud (using someone else's credentials)
--     - Telehealth abuse (billing in-person rates for remote services)
--
-- NOTABLE FINDINGS:
--   - Multiple TX dental chains (Smile Magic, Planet Oral, Texas Kids Dental)
--     have servicing dentists registered in NV, CA, AZ, CO, NY
--   - Diamond One Dental (El Paso) has $7.5M billed through a Las Vegas dentist
--   - This pattern is especially common in Medicaid dental services
-- =============================================================================

SELECT
    s.BILLING_PROVIDER_NPI_NUM as billing_npi,
    COALESCE(bp.org_name, CONCAT(bp.last_name, ', ', bp.first_name)) as billing_provider,
    bp.city as billing_city,
    bp.state as billing_state,
    s.SERVICING_PROVIDER_NPI_NUM as servicing_npi,
    COALESCE(sp.org_name, CONCAT(sp.last_name, ', ', sp.first_name)) as servicing_provider,
    sp.city as servicing_city,
    sp.state as servicing_state,
    round(SUM(s.TOTAL_PAID), 2) as total_paid,
    SUM(s.TOTAL_CLAIMS) as total_claims
FROM texas_medicaid_spending s
JOIN texas_providers bp ON bp.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
WHERE sp.state NOT IN ('TX', '')
  AND sp.state IS NOT NULL
GROUP BY
    s.BILLING_PROVIDER_NPI_NUM, billing_provider, bp.city, bp.state,
    s.SERVICING_PROVIDER_NPI_NUM, servicing_provider, sp.city, sp.state
HAVING total_paid >= 100000
ORDER BY total_paid DESC
LIMIT 50
FORMAT PrettyCompact;


-- =============================================================================
-- BONUS: OUT-OF-STATE SPENDING SUMMARY BY STATE
-- =============================================================================
-- Quick summary of how much TX Medicaid spending flows through servicing
-- providers registered in each state. Useful for understanding the scale.
-- =============================================================================

SELECT
    sp.state as servicing_state,
    COUNT(DISTINCT s.SERVICING_PROVIDER_NPI_NUM) as num_providers,
    round(SUM(s.TOTAL_PAID) / 1e6, 2) as total_paid_millions,
    SUM(s.TOTAL_CLAIMS) as total_claims
FROM texas_medicaid_spending s
JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
WHERE sp.state NOT IN ('TX', '')
  AND sp.state IS NOT NULL
GROUP BY sp.state
ORDER BY total_paid_millions DESC
LIMIT 25
FORMAT PrettyCompact;


-- =============================================================================
-- BONUS: MULTI-SIGNAL CROSS-REFERENCE
-- =============================================================================
-- Find providers that appear suspicious across MULTIPLE fraud signals.
-- Providers flagged by 3+ different detection methods are highest priority.
--
-- This query identifies providers that are:
--   (A) Per-beneficiary outliers (>5x median) with >$1M billing, AND
--   (B) Have >80% procedure concentration, AND/OR
--   (C) Show >100% YoY growth
-- =============================================================================

WITH outlier_providers AS (
    -- Providers with >5x median per-beneficiary spending
    SELECT DISTINCT BILLING_PROVIDER_NPI_NUM as npi
    FROM (
        SELECT
            BILLING_PROVIDER_NPI_NUM,
            HCPCS_CODE,
            SUM(TOTAL_PAID) as total_paid,
            SUM(TOTAL_UNIQUE_BENEFICIARIES) as total_benes,
            SUM(TOTAL_PAID) / SUM(TOTAL_UNIQUE_BENEFICIARIES) as ppb
        FROM texas_medicaid_spending
        GROUP BY BILLING_PROVIDER_NPI_NUM, HCPCS_CODE
        HAVING total_benes >= 10 AND total_paid >= 1000000
    ) sub
    WHERE ppb > (
        SELECT median(SUM(TOTAL_PAID) / SUM(TOTAL_UNIQUE_BENEFICIARIES))
        FROM texas_medicaid_spending
        WHERE HCPCS_CODE = sub.HCPCS_CODE
        GROUP BY BILLING_PROVIDER_NPI_NUM
        HAVING SUM(TOTAL_UNIQUE_BENEFICIARIES) >= 10
    ) * 5
),
concentrated_providers AS (
    -- Providers with >80% in one code and >$5M total
    SELECT DISTINCT npi FROM (
        SELECT
            s.BILLING_PROVIDER_NPI_NUM as npi,
            SUM(s.TOTAL_PAID) as code_total,
            (SELECT SUM(TOTAL_PAID) FROM texas_medicaid_spending
             WHERE BILLING_PROVIDER_NPI_NUM = s.BILLING_PROVIDER_NPI_NUM) as grand_total
        FROM texas_medicaid_spending s
        GROUP BY s.BILLING_PROVIDER_NPI_NUM, s.HCPCS_CODE
        HAVING grand_total >= 5000000
    ) sub
    WHERE code_total / grand_total > 0.80
),
growth_providers AS (
    -- Providers with >100% YoY growth for 2+ years
    SELECT npi FROM (
        SELECT y1.npi, count(*) as growth_years
        FROM (
            SELECT BILLING_PROVIDER_NPI_NUM as npi,
                   substring(CLAIM_FROM_MONTH, 1, 4) as yr,
                   SUM(TOTAL_PAID) as annual_paid
            FROM texas_medicaid_spending
            GROUP BY npi, yr HAVING annual_paid >= 100000
        ) y1
        JOIN (
            SELECT BILLING_PROVIDER_NPI_NUM as npi,
                   substring(CLAIM_FROM_MONTH, 1, 4) as yr,
                   SUM(TOTAL_PAID) as annual_paid
            FROM texas_medicaid_spending
            GROUP BY npi, yr HAVING annual_paid >= 100000
        ) y2 ON y1.npi = y2.npi AND CAST(y2.yr AS Int32) = CAST(y1.yr AS Int32) + 1
        WHERE (y2.annual_paid - y1.annual_paid) / y1.annual_paid > 1.0
        GROUP BY y1.npi
        HAVING growth_years >= 2
    )
)
SELECT
    npi,
    COALESCE(p.org_name, CONCAT(p.last_name, ', ', p.first_name)) as provider_name,
    p.city,
    p.taxonomy_code,
    (npi IN (SELECT npi FROM outlier_providers)) as is_outlier,
    (npi IN (SELECT npi FROM concentrated_providers)) as is_concentrated,
    (npi IN (SELECT npi FROM growth_providers)) as has_explosive_growth,
    toUInt8(npi IN (SELECT npi FROM outlier_providers))
        + toUInt8(npi IN (SELECT npi FROM concentrated_providers))
        + toUInt8(npi IN (SELECT npi FROM growth_providers)) as signal_count,
    round(SUM(s.TOTAL_PAID), 2) as total_paid
FROM texas_medicaid_spending s
LEFT JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
WHERE s.BILLING_PROVIDER_NPI_NUM IN (SELECT npi FROM outlier_providers)
   OR s.BILLING_PROVIDER_NPI_NUM IN (SELECT npi FROM concentrated_providers)
   OR s.BILLING_PROVIDER_NPI_NUM IN (SELECT npi FROM growth_providers)
GROUP BY npi, provider_name, p.city, p.taxonomy_code
HAVING signal_count >= 2
ORDER BY signal_count DESC, total_paid DESC
LIMIT 30
FORMAT PrettyCompact;
