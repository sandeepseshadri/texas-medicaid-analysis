# Where Does Texas Medicaid Money Go?

An open data deep dive into Texas Medicaid provider spending patterns using the HHS DOGE dataset.

**[Read the full article](article.md)**

![Texas Medicaid Spending by Year](charts/overview_yearly.png)

## What This Is

I saw people on X digging into the newly released HHS DOGE Medicaid Provider Spending dataset and wanted to try it myself. I have no background in healthcare or fraud detection — just curiosity and data skills. I picked Texas because I live here.

I assembled 5 public datasets, loaded ~11.3 million rows into a ClickHouse database, and explored what the numbers say. The findings are **statistical patterns**, not accusations — things that look unusual and might be worth a closer look by people who actually know this domain.

A lot of this was possible thanks to [Claude Code](https://docs.anthropic.com/en/docs/claude-code).

## Key Findings

1. **COVID policy drove a 512% spending increase** — Monthly TX Medicaid spending jumped from ~$166M (2018–2020) to ~$1B+ (2021–2024) after federal policy prevented states from disenrolling beneficiaries
2. **Home health dominates** — Nearly 40% of all spending flows through a handful of attendant care codes, billed by ~2,500 agencies
3. **50 providers bill >80% through a single procedure code** — could be legitimate specialization or something else
4. **Out-of-state servicing providers** — Multiple dental chains have servicing dentists registered in CA, NV, NY, AZ billing through Texas entities
5. **25 deactivated NPIs billed $148.5M** — including one NPI deactivated in 2007 that billed $83M from 2018–2024
6. **200 billing spike events across 51 providers** — months where spending exceeded 300% of the trailing 6-month average
7. **30 providers show sustained >100% year-over-year growth** — concentrated in home health, behavioral health, and clinical labs
8. **30 providers flagged by 2+ independent signals** — the highest-priority patterns for further examination

## Data Sources

| Source | Description | Link |
|--------|-------------|------|
| HHS DOGE Medicaid Provider Spending | 227M rows of claims data (2018–2024) | [healthdata.gov](https://healthdata.gov/dataset/Medicaid-Provider-Spending/cke2-52do) |
| NPPES Provider Registry | Provider names, addresses, specialties, deactivation status | [CMS NPPES](https://download.cms.gov/nppes/NPI_Files.html) |
| HCPCS Code Descriptions | Human-readable names for procedure codes | [CMS HCPCS](https://www.cms.gov/medicare/coding-billing/healthcare-common-procedure-system) |
| Texas City Population | City-level population estimates for 249 TX cities | Assembled from census data |

## Project Structure

```
├── article.md                      # Full writeup with all findings
├── texas_medicaid_analysis.ipynb   # Jupyter notebook (all analysis + 20 charts)
├── data_model.sql                  # ClickHouse table definitions
├── fraud_queries.sql               # Standalone SQL queries
├── GLOSSARY.md                     # Plain-English healthcare terms
├── data/
│   ├── hcpcs_export.csv            # HCPCS procedure code descriptions
│   ├── servicing_providers_export.csv  # Out-of-state servicing providers
│   ├── servicing_npi_list.csv      # Servicing provider NPI list
│   └── texas_city_population.csv   # TX city populations
├── charts/                         # All 20 generated visualizations
│   ├── overview_yearly.png
│   ├── covid_spending_spike.png
│   ├── billing_spikes.png
│   └── ... (17 more)
└── docs/                           # Reference PDFs and source files
    ├── Data_Dissemination_File-Code_Values.pdf
    ├── Data_Dissemination_File-Readme.pdf
    └── hcpc2026_jan_anweb_01122026/
```

## Reproducing the Analysis

### Prerequisites

- **ClickHouse** — columnar database for fast analytical queries
- **Python 3.10+** with packages: `clickhouse-connect matplotlib pandas jupyter numpy seaborn duckdb`
- **Large data files** (not included in repo — too large for GitHub):
  - `medicaid-provider-spending.parquet` (2.9 GB) — from [HHS DOGE](https://healthdata.gov/dataset/Medicaid-Provider-Spending/cke2-52do)
  - NPPES data dissemination (~10 GB) — from [CMS](https://download.cms.gov/nppes/NPI_Files.html)

### Steps

1. Install ClickHouse and start the server
2. Create the database and tables: `clickhouse client < data_model.sql`
3. Download the parquet and NPPES files
4. Use DuckDB to filter to Texas and load into ClickHouse (see data pipeline below)
5. Run the notebook: `jupyter notebook texas_medicaid_analysis.ipynb`

### Data Pipeline

The large national files are filtered to Texas using DuckDB before loading into ClickHouse:

```python
import duckdb
con = duckdb.connect()

# Filter NPPES to Texas providers
con.execute("""
    COPY (
        SELECT CAST(NPI AS BIGINT) as NPI, CAST("Entity Type Code" AS INT) as entity_type,
               "Provider Organization Name (Legal Business Name)" as org_name,
               "Provider Last Name (Legal Name)" as last_name,
               "Provider First Name" as first_name,
               "Provider Business Practice Location Address City Name" as city,
               "Provider Business Practice Location Address State Name" as state,
               "Provider Business Practice Location Address Postal Code" as zip_code,
               "Healthcare Provider Taxonomy Code_1" as taxonomy_code,
               "Provider Sex Code" as sex,
               "NPI Deactivation Date" as deactivation_date
        FROM read_csv('NPPES_Data_Dissemination_*/npidata_pfile_*.csv', all_varchar=true, header=true)
        WHERE "Provider Business Practice Location Address State Name" = 'TX'
    ) TO 'tx_providers_export.csv' (HEADER, DELIMITER ',')
""")

# Filter spending to Texas billing providers
con.execute("""
    COPY (
        SELECT * FROM read_parquet('medicaid-provider-spending.parquet')
        WHERE BILLING_PROVIDER_NPI_NUM IN (SELECT NPI FROM read_csv_auto('tx_providers_export.csv'))
    ) TO 'tx_spending_export.csv' (HEADER, DELIMITER ',')
""")
```

Then load into ClickHouse:
```bash
clickhouse client -d medicaid_tx --query \
  "INSERT INTO texas_providers SELECT * FROM input(...) FORMAT CSVWithNames" < tx_providers_export.csv
clickhouse client -d medicaid_tx --query \
  "INSERT INTO texas_medicaid_spending SELECT * FROM input(...) FORMAT CSVWithNames" < tx_spending_export.csv
```

## Database Schema

The ClickHouse database `medicaid_tx` contains:

| Table | Rows | Description |
|-------|------|-------------|
| `texas_medicaid_spending` | 11,256,905 | Claims by provider + HCPCS code + month |
| `texas_providers` | 581,120 | TX billing providers from NPPES |
| `all_servicing_providers` | 12,410 | Out-of-state servicing providers |
| `hcpcs_codes` | 9,006 | HCPCS Level II procedure code descriptions |
| `texas_city_population` | 249 | TX city population estimates |

See `data_model.sql` for full table definitions.

## Charts

All 20 visualizations are in the `charts/` directory. Here are a few highlights:

| Chart | What It Shows |
|-------|---------------|
| `overview_yearly.png` | TX Medicaid spending from $1.8B (2018) to $13.1B (2023) |
| `covid_spending_spike.png` | The 512% monthly spending increase in late 2020 |
| `procedure_concentration.png` | Providers with >80% of billing from one code |
| `deactivated_npi_billing.png` | $148.5M billed through deactivated NPIs |
| `billing_spikes.png` | 200 billing spike events across 51 providers |
| `impossible_distance.png` | Out-of-state servicing providers in TX claims |

## Disclaimer

All findings are statistical patterns, not conclusions about intent or wrongdoing. This analysis was performed on publicly available data by someone with no healthcare or fraud detection background. Any real conclusions would require clinical chart reviews, site visits, and domain expertise.
