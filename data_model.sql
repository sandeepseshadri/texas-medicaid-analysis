-- =============================================================================
-- TEXAS MEDICAID FRAUD DETECTION — DATA MODEL
-- =============================================================================
-- Database: medicaid_tx (ClickHouse)
-- To recreate: clickhouse client < data_model.sql
-- =============================================================================

CREATE DATABASE IF NOT EXISTS medicaid_tx;

-- =============================================================================
-- TABLE: texas_medicaid_spending
-- =============================================================================
-- Source: medicaid-provider-spending.parquet (227M rows nationally, filtered to
--         TX billing providers → 11.3M rows)
-- Grain: One row per billing_provider + servicing_provider + HCPCS_code + month
-- Period: 2018-01 through 2024-10
--
-- This is the core claims table. Each row represents aggregated Medicaid
-- spending for a specific combination of:
--   - Who billed (billing provider NPI)
--   - Who performed the service (servicing provider NPI)
--   - What procedure/service (HCPCS code)
--   - What month (claim_from_month)
--
-- The billing provider is the entity that submits the claim to Medicaid.
-- The servicing provider is the individual who actually performed the service.
-- These can be the same (solo practitioner) or different (doctor billing
-- through a hospital or group practice).
-- =============================================================================

CREATE TABLE IF NOT EXISTS medicaid_tx.texas_medicaid_spending (
    -- The NPI of the entity that submitted the claim to Medicaid.
    -- Usually an organization (hospital, clinic, home health agency).
    -- String because a small number of atypical IDs are alphanumeric (e.g., A565813600).
    BILLING_PROVIDER_NPI_NUM String,

    -- The NPI of the individual who performed the service.
    -- Nullable because some claims only have a billing provider.
    -- Can be the same as the billing NPI for solo practitioners.
    SERVICING_PROVIDER_NPI_NUM Nullable(String),

    -- Healthcare Common Procedure Coding System code identifying the service.
    -- Level I (CPT): 5-digit numeric (e.g., 99213 = office visit)
    -- Level II (HCPCS): alphanumeric (e.g., S5125 = attendant care, T1000 = private duty nursing)
    HCPCS_CODE String,

    -- Year-month of the claim, formatted as 'YYYY-MM' (e.g., '2023-05').
    CLAIM_FROM_MONTH String,

    -- Count of unique Medicaid beneficiaries (patients) in this aggregation.
    -- Note: summing across months will double-count patients seen in multiple months.
    TOTAL_UNIQUE_BENEFICIARIES UInt32,

    -- Total number of claim lines submitted.
    TOTAL_CLAIMS UInt32,

    -- Total dollar amount paid by Medicaid for these claims.
    TOTAL_PAID Float64
)
ENGINE = MergeTree()
ORDER BY (BILLING_PROVIDER_NPI_NUM, HCPCS_CODE, CLAIM_FROM_MONTH)
COMMENT 'TX Medicaid claims aggregated by provider + code + month. 11.3M rows, 2018-2024.';


-- =============================================================================
-- TABLE: texas_providers
-- =============================================================================
-- Source: NPPES (National Plan and Provider Enumeration System) registry
--         npidata_pfile_20050523-20260208.csv (10GB, filtered to state=TX)
-- Grain: One row per NPI (unique provider)
-- Count: 581,120 Texas providers
--
-- Contains registration information for every healthcare provider in Texas.
-- Used to look up provider names, locations, specialties, and entity types
-- for the billing providers in the spending data.
-- =============================================================================

CREATE TABLE IF NOT EXISTS medicaid_tx.texas_providers (
    -- National Provider Identifier — unique 10-digit ID assigned to every
    -- healthcare provider in the US. This is the primary key.
    NPI UInt64,

    -- 1 = Individual (a single person: doctor, nurse, therapist)
    -- 2 = Organization (hospital, clinic, group practice, home health agency)
    entity_type UInt8,

    -- Legal business name (for organizations, entity_type=2).
    -- NULL for individual providers.
    org_name Nullable(String),

    -- Provider's last name (for individuals, entity_type=1).
    -- NULL for organizations.
    last_name Nullable(String),

    -- Provider's first name (for individuals, entity_type=1).
    -- NULL for organizations.
    first_name Nullable(String),

    -- City of the provider's primary business practice location.
    city Nullable(String),

    -- State of the provider's primary business practice location.
    -- Always 'TX' in this table (filtered during load).
    state Nullable(String),

    -- ZIP code of the provider's primary business practice location.
    -- 9-digit format (e.g., '787465776' = 78746-5776).
    zip_code Nullable(String),

    -- Healthcare Provider Taxonomy Code — classifies the provider's specialty.
    -- Examples:
    --   207R00000X = Internal Medicine
    --   261QA1903X = Acute Care Hospital
    --   251E00000X = Home Health Aide Agency
    --   251J00000X = Home Health Agency
    --   291U00000X = Clinical Laboratory
    --   208000000X = Pediatrics
    -- Full taxonomy list: https://taxonomy.nucc.org/
    taxonomy_code Nullable(String),

    -- M = Male, F = Female. Only populated for individual providers.
    sex Nullable(String),

    -- Date the NPI was deactivated (format varies). NULL if still active.
    -- A deactivated NPI that still appears in spending data is suspicious.
    deactivation_date Nullable(String)
)
ENGINE = MergeTree()
ORDER BY NPI
COMMENT 'TX healthcare providers from NPPES registry. 581K rows.';


-- =============================================================================
-- TABLE: all_servicing_providers
-- =============================================================================
-- Source: NPPES registry, filtered to NPIs that appear as SERVICING_PROVIDER
--         in texas_medicaid_spending but are NOT in texas_providers (i.e.,
--         providers registered outside Texas).
-- Grain: One row per NPI
-- Count: 12,410 out-of-state providers
--
-- These are providers registered in other states (CA, FL, LA, NY, etc.) who
-- appear as servicing providers on Texas Medicaid claims. Needed for the
-- "Impossible Distance" fraud detection — if a billing entity in Houston has
-- a servicing provider registered in Las Vegas, that's suspicious.
--
-- Top states represented: CA (1,110), FL (1,015), LA (826), AZ (538), OK (535)
-- =============================================================================

CREATE TABLE IF NOT EXISTS medicaid_tx.all_servicing_providers (
    NPI UInt64,
    entity_type UInt8,
    org_name Nullable(String),
    last_name Nullable(String),
    first_name Nullable(String),
    city Nullable(String),
    state Nullable(String),       -- NOT limited to TX — can be any state
    zip_code Nullable(String),
    taxonomy_code Nullable(String),
    sex Nullable(String),
    deactivation_date Nullable(String)
)
ENGINE = MergeTree()
ORDER BY NPI
COMMENT 'Out-of-state servicing providers referenced in TX Medicaid claims. 12.4K rows.';


-- =============================================================================
-- TABLE: hcpcs_codes
-- =============================================================================
-- Source: HCPC2026_JAN_ANWEB_01122026.txt (CMS HCPCS code file, fixed-width)
-- Grain: One row per HCPCS code
-- Count: 9,006 codes
--
-- Contains human-readable descriptions for HCPCS Level II codes (A-V series).
-- Note: CPT codes (numeric 00000-99999) are NOT included because they are
-- copyrighted by the AMA. For those codes, you'll need to refer to CPT
-- documentation separately.
--
-- Common codes in TX Medicaid:
--   S5125  Attendant care service, per 15 minutes
--   T1000  Private duty nursing/independent nursing
--   T1015  Clinic service
--   T1019  Personal care services, per 15 minutes
--   T1017  Targeted case management
--   H2015  Comprehensive community support services, per 15 min
--   H2016  Comprehensive community support services, per diem
--   H2017  Psychosocial rehabilitation services, per 15 min
--   T2046  Hospice long-term care, room and board
--   A0425  Ground mileage, per statute mile
--   A0427  ALS1 emergency transport
--   G0378  Hospital observation per hour
--   S9123  Nursing care in the home by RN
-- =============================================================================

CREATE TABLE IF NOT EXISTS medicaid_tx.hcpcs_codes (
    -- 5-character alphanumeric code (e.g., 'S5125', 'A0425', 'H2017')
    code String,

    -- Short description (up to 28 characters). More usable in query output.
    short_description Nullable(String),

    -- Long description (up to 80 characters). More detail but harder to read
    -- in tabular output.
    long_description Nullable(String)
)
ENGINE = MergeTree()
ORDER BY code
COMMENT 'HCPCS Level II procedure code descriptions. 9K codes.';


-- =============================================================================
-- RELATIONSHIPS
-- =============================================================================
--
--  texas_medicaid_spending
--    ├── BILLING_PROVIDER_NPI_NUM  →  texas_providers.NPI
--    ├── SERVICING_PROVIDER_NPI_NUM  →  texas_providers.NPI
--    │                                  OR all_servicing_providers.NPI
--    └── HCPCS_CODE  →  hcpcs_codes.code
--
-- Join patterns:
--
--   -- Spending with billing provider info
--   SELECT ...
--   FROM texas_medicaid_spending s
--   LEFT JOIN texas_providers p ON p.NPI = toUInt64OrZero(s.BILLING_PROVIDER_NPI_NUM)
--
--   -- Spending with HCPCS description
--   SELECT ...
--   FROM texas_medicaid_spending s
--   LEFT JOIN hcpcs_codes h ON h.code = s.HCPCS_CODE
--
--   -- Spending with servicing provider info (TX providers)
--   SELECT ...
--   FROM texas_medicaid_spending s
--   LEFT JOIN texas_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
--
--   -- Spending with out-of-state servicing provider info
--   SELECT ...
--   FROM texas_medicaid_spending s
--   JOIN all_servicing_providers sp ON sp.NPI = toUInt64OrZero(s.SERVICING_PROVIDER_NPI_NUM)
--
-- Note: toUInt64OrZero() is needed because BILLING_PROVIDER_NPI_NUM and
-- SERVICING_PROVIDER_NPI_NUM are String type (a few non-numeric IDs exist
-- like 'A565813600'), while NPI in provider tables is UInt64.
--
-- =============================================================================


-- =============================================================================
-- TABLE: texas_city_population
-- =============================================================================
-- Source: 2024 population estimates for Texas cities
-- Grain: One row per city
-- Count: 249 cities
-- =============================================================================

CREATE TABLE IF NOT EXISTS medicaid_tx.texas_city_population (
    city String,
    population UInt32
)
ENGINE = MergeTree()
ORDER BY city
COMMENT 'TX city population estimates (2024). 249 rows.';


-- =============================================================================
-- TABLE: cdt_codes
-- =============================================================================
-- Source: ADA Current Dental Terminology (CDT) code descriptions
--         Manually compiled for codes appearing in TX Medicaid dental claims
-- Grain: One row per CDT code
-- Count: ~600 codes
--
-- D-codes (D0000-D9999) are ADA-copyrighted CDT codes used for dental
-- procedures. Unlike HCPCS Level II codes, CMS does not publish these
-- descriptions freely. This table provides short descriptions for analysis.
--
-- Categories: Diagnostic, Preventive, Restorative, Endodontics, Periodontics,
--             Prosthodontics (Removable/Fixed), Oral Surgery, Orthodontics,
--             Implant Services, Maxillofacial Prosthetics, Adjunctive General
-- =============================================================================

CREATE TABLE IF NOT EXISTS medicaid_tx.cdt_codes (
    -- CDT code (e.g., 'D7210', 'D5130')
    code String,

    -- Short description of the procedure
    short_description Nullable(String),

    -- Category grouping (e.g., 'Oral Surgery', 'Prosthodontics Removable')
    category Nullable(String)
)
ENGINE = MergeTree()
ORDER BY code
COMMENT 'ADA CDT dental procedure code descriptions. ~600 codes.';


-- =============================================================================
-- TABLE: dental_taxonomy_codes
-- =============================================================================
-- Source: NUCC (National Uniform Claim Committee) taxonomy list
-- Grain: One row per 1223* taxonomy code (dentistry sub-specialties)
-- Count: 13 codes
--
-- Small static lookup table — no CSV needed, data is INSERTed directly.
-- Join to texas_providers / all_servicing_providers on taxonomy_code = code.
--
-- NOTE: Do NOT use LIKE '1223P%' to identify a single specialty — P-codes
-- cover four distinct specialties: Oral Pathology, Pediatrics, Periodontics,
-- and Prosthodontics. Always join to this table for accurate specialty labels.
-- =============================================================================

CREATE TABLE IF NOT EXISTS medicaid_tx.dental_taxonomy_codes (
    -- Full 10-character NUCC taxonomy code (e.g., '1223G0001X')
    code String,

    -- Human-readable specialty name
    specialty String,

    -- Brief description of what this specialty does
    notes Nullable(String)
)
ENGINE = MergeTree()
ORDER BY code
COMMENT 'NUCC dental taxonomy code descriptions. 13 rows. Populated via INSERT.';

INSERT INTO medicaid_tx.dental_taxonomy_codes (code, specialty, notes) VALUES
    ('122300000X', 'Dentist (Unspecified)',                    'Generic code — no sub-specialty declared by the provider'),
    ('1223G0001X', 'General Practice Dentist',                 'Typical family dentist; highest volume in Medicaid'),
    ('1223D0001X', 'Dental Public Health',                     'Community and population-level dental care'),
    ('1223D0004X', 'Dental Anesthesiology',                    'Sedation and general anesthesia for dental procedures'),
    ('1223E0200X', 'Endodontics',                              'Root canals and treatment of dental pulp'),
    ('1223P0106X', 'Oral & Maxillofacial Pathology',           'Diagnosis of diseases of the oral cavity and jaw'),
    ('1223P0221X', 'Pediatric Dentistry',                      'Dental care for children; high Medicaid exposure'),
    ('1223P0300X', 'Periodontics',                             'Gum disease treatment and implant placement'),
    ('1223P0700X', 'Prosthodontics',                           'Dentures, implants, bridges, and crowns'),
    ('1223S0112X', 'Oral & Maxillofacial Surgery',             'Tooth extractions, jaw surgery, facial trauma'),
    ('1223X0008X', 'Orofacial Pain',                           'TMJ disorders and chronic facial pain'),
    ('1223X0400X', 'Orthodontics & Dentofacial Orthopedics',   'Braces, aligners, bite correction'),
    ('1223X2210X', 'Oral Medicine',                            'Management of medically complex dental patients');


-- =============================================================================
-- SUPPLEMENTARY: DuckDB DATABASE
-- =============================================================================
-- File: medicaid_texas.duckdb (13.7GB)
-- Contains the FULL national dataset plus TX-filtered views.
--
-- Tables:
--   medicaid_spending         227,083,361 rows  (full national, all 50 states)
--   texas_billing_spending     11,256,905 rows  (TX billing providers, with joined provider info)
--   texas_servicing_spending    9,732,799 rows  (TX servicing providers)
--   texas_providers               581,120 rows  (TX providers from NPPES)
--
-- Connect with:
--   import duckdb
--   con = duckdb.connect('medicaid_texas.duckdb', read_only=True)
--   con.execute("SELECT COUNT(*) FROM medicaid_spending").fetchone()
-- =============================================================================
