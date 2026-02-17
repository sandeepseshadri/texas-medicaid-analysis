# Where Does Texas Medicaid Money Go? An Open Data Deep Dive

## What I Set Out to Do

The federal government recently released the **HHS DOGE Medicaid Provider Spending dataset** — 227 million rows of Medicaid claims data spanning 2018 to 2024, covering every state. It's one of the largest public healthcare spending datasets ever made available. I saw a lot of people on X digging into it and finding interesting things, and I wanted to try it myself.

I have no background in healthcare or fraud detection — I'm just a curious person who likes working with data. A lot of this was possible thanks to [Claude Code](https://docs.anthropic.com/en/docs/claude-code), which helped me write the SQL queries, build the analysis pipeline, generate the visualizations, and even write this article. I picked Texas because I live here, and it happens to be one of the largest Medicaid programs in the country (~11.3 million rows of claims). I spent time assembling multiple data sources, loading them into a database, and exploring what the numbers actually say.

This isn't an accusation of wrongdoing. I'm not qualified to make those calls. These are **statistical patterns** — things that look unusual and might be worth a closer look by people who actually know this domain. Some have perfectly legitimate explanations. Others might not.

---

## Assembling the Data

No single dataset tells the full story. To make sense of the spending data, I had to pull from several sources and connect them:

**1. [Medicaid Provider Spending (HHS DOGE)](https://healthdata.gov/dataset/Medicaid-Provider-Spending/cke2-52do)**
The core dataset. ~11.3 million rows for Texas alone, covering 581,000 providers. Each row links a billing provider to a specific HCPCS procedure code for a given month — how many claims, how many beneficiaries, how much was paid.

**2. [NPPES Provider Registry (CMS)](https://download.cms.gov/nppes/NPI_Files.html)**
The National Plan and Provider Enumeration System — the official registry of every healthcare provider's NPI number. This gave me provider names, addresses, specialties, organizational vs. individual status, and critically: whether an NPI has been **deactivated** (and when).

**3. Servicing Provider Data**
The spending data tells you who *billed* a claim, but not always who *performed* the service. The spending dataset includes a servicing provider NPI column, but those providers aren't always in the Texas NPPES file (since they may be registered in other states). I pulled their details from the full national NPPES registry.

**4. [HCPCS Code Descriptions (CMS)](https://www.cms.gov/medicare/coding-billing/healthcare-common-procedure-system)**
Healthcare procedure codes are opaque by default — "S5125" means nothing until you learn it's "attendant care, per 15 minutes." I loaded the official HCPCS descriptions so every code in the analysis has a human-readable name.

**5. Texas City Population Data**
To normalize spending by population, I assembled city-level population estimates for 249 Texas cities.

I loaded everything into a **ClickHouse** database — a columnar analytics engine designed for exactly this kind of work — and used Python (pandas, matplotlib) in a Jupyter notebook to explore.

---

## What Texas Medicaid Actually Spends Money On

Before looking for anomalies, I needed to understand what *normal* looks like.

**Total spending by year:**

| Year | Total Paid | Claims | Providers |
|------|-----------|--------|-----------|
| 2018 | $1.8B | 48M | 9,355 |
| 2019 | $2.0B | 52M | 9,526 |
| 2020 | $3.6B | 82M | 17,751 |
| 2021 | $11.1B | 236M | 21,974 |
| 2022 | $12.8B | 251M | 21,547 |
| 2023 | $13.1B | 244M | 21,573 |
| 2024 | $11.7B | 201M | 19,452 |

![Texas Medicaid Spending by Year](charts/overview_yearly.png)

That jump from $2B to $11B is real — and it has a clear explanation (more on that below).

**The biggest single category is home health attendant care.** Code S5125 ("attendant care, per 15 minutes") is the #1 code every single year, growing from $766M in 2018 to $3.5B in 2024. Nearly 40% of all Texas Medicaid spending flows through just a handful of home health procedure codes, billed by roughly 2,500 agencies.

![Top 20 HCPCS Codes by Total Spending](charts/top_hcpcs_codes.png)

![Spending by Service Category](charts/spending_by_category.png)

![Spending by Category Over Time](charts/spending_by_category_year.png)

The composition of spending also shifted over time. Some codes grew dramatically while others stayed flat — the chart below tracks how the top 5 codes evolved year by year.

![Top 5 HCPCS Codes by Year](charts/top5_hcpcs_per_year.png)

![Top 5 HCPCS Code Trends Over Time](charts/top5_hcpcs_trends.png)

A month-by-month heatmap reveals seasonal patterns and the structural break in late 2020 even more clearly:

![Spending Heatmap by HCPCS Code Over Time](charts/spending_heatmap.png)

The top 3 provider specialties — Home Health Agencies, Clinic/Group Practices, and Hospitals — account for $30.9B of the $56.2B total.

![Spending by Provider Specialty](charts/spending_by_specialty.png)

---

## Interesting Finding #1: The COVID Spending Step-Change

The most dramatic pattern in the data isn't an anomaly — it's **policy**.

In late 2020, the **Families First Coronavirus Response Act (FFCRA)** imposed a continuous enrollment mandate: states could not disenroll Medicaid beneficiaries during the public health emergency. Monthly Texas Medicaid spending jumped from ~$166M average (2018–Sep 2020) to over **$1 billion per month** starting Nov 2020 — a **512% increase**.

This wasn't a gradual ramp. Spending nearly tripled in the span of two months (Sep 2020: $249M → Nov 2020: $708M).

![COVID-19 Spending Step-Change](charts/covid_spending_spike.png)

The key drivers of the increase:

| Code | Description | Pre-COVID Monthly Avg | Post-COVID Monthly Avg | Change |
|------|-------------|----------------------|----------------------|--------|
| S5125 | Attendant care / 15 min | $746M | $2,855M | +$2,109M |
| T1000 | Private duty nursing | $17M | $737M | +$720M |
| T1015 | Clinic services | $38M | $376M | +$339M |
| T1019 | Personal care / 15 min | $84M | $299M | +$215M |

![Key Drivers of the COVID Spending Increase](charts/covid_drivers.png)

This matters because every other pattern in the data has to be interpreted against this backdrop. A provider whose billing tripled in 2021 might just be serving more enrolled patients — or they might be taking advantage of the expanded pool.

---

## Interesting Finding #2: Extreme Provider Concentration

When I looked at non-hospital providers billing the most, **13 of the top 25 were home health agencies**, combining for over $4.2 billion in spending. Many of these agencies bill almost entirely through a single procedure code.

![Top Non-Hospital Providers](charts/top_providers_non_hospital.png)

I flagged **50 providers** where more than 80% of their total billing (over $1M) came from a single HCPCS code. When an entity bills millions of dollars through a single procedure code, it may be perfectly legitimate specialization — or it may indicate a billing operation optimized around one reimbursable service.

![Procedure Concentration — Providers with >80% of Billing from One Code](charts/procedure_concentration.png)

I also plotted claims-per-beneficiary against total spending. Providers in the upper-right quadrant — high total paid AND high claims per patient — stand out as worth examining.

![Claims per Beneficiary vs Total Paid](charts/claims_per_bene_scatter.png)

---

## Interesting Finding #3: Out-of-State Servicing Providers

Here's where the billing vs. servicing provider distinction gets interesting.

A billing provider is the entity that submits the claim (often an agency). The servicing provider is the individual who actually performed the service (a doctor, nurse, or aide). In total, 25,845 billing providers used 81,017 distinct servicing providers to deliver $21.9B in services.

![Servicing Provider Overview](charts/servicing_provider_overview.png)

I joined these two datasets and looked for cases where the billing provider is in Texas but the servicing provider is registered in a different state.

The top out-of-state servicing provider locations:

| State | Providers | Total Paid |
|-------|-----------|-----------|
| California | 1,110 | $196M |
| New York | 488 | $113M |
| Florida | 1,015 | $110M |
| Louisiana | 826 | $96M |
| Arizona | 538 | $73M |

![Out-of-State Servicing Providers Billing Through Texas Entities](charts/impossible_distance.png)

Some of this is expected — providers near state borders (Louisiana, Oklahoma, New Mexico) or traveling specialists. But multiple Medicaid **dental chains** (e.g., Smile Magic, Planet Oral, Texas Kids Dental) had servicing dentists registered in Nevada, California, Arizona, Colorado, and New York. While traveling providers are a real practice, seeing this pattern across multiple chains is worth a closer look.

I also looked for potential "billing mills" — small entities with an unusually high number of distinct servicing providers billing through them. A small clinic with 50+ different servicing doctor NPIs could indicate NPI misuse.

![Ghost Clinic / Billing Mill Detection](charts/ghost_clinics.png)

---

## Interesting Finding #4: Deactivated NPIs Still Billing

Every healthcare provider has a unique National Provider Identifier (NPI). When a provider closes, retires, or is sanctioned, their NPI gets **deactivated** in the federal registry.

I cross-referenced the spending data against NPI deactivation dates and found **25 providers with deactivated NPIs** that still appeared in the spending data — collectively billing **$148.5 million**.

The most striking case: **Nurses Unlimited Inc.** (Odessa, TX) had its NPI deactivated in **February 2007** but appears in spending data from 2018 through November 2024, billing **$83 million** over that period. There may be an administrative explanation (reactivation, data lag, successor entities), but the gap between deactivation and continued billing is notable.

![Deactivated NPIs Still Appearing in Spending Data](charts/deactivated_npi_billing.png)

---

## Interesting Finding #5: Billing Spikes

For each provider and procedure code, I calculated a trailing 6-month spending average and flagged months where spending exceeded **300% of that average**. This approach would have flagged the pattern seen in the well-publicized [Minnesota autism services case](https://www.justice.gov/usao-mn/pr/feeding-our-future-fraud-scheme) early on.

I found **200 spike events** across **51 unique providers**.

One example: **AOC TX, LLC** (Sherman, TX) showed multiple extreme spikes in T1000 (private duty nursing), with year-over-year growth of **1,664%** in one year, reaching $121M in annual billing — almost entirely from a single procedure code.

![Billing Spike Detection — Providers with >300% Monthly Spikes](charts/billing_spikes.png)

---

## Interesting Finding #6: Sustained Explosive Growth

Beyond single-month spikes, I looked for providers with **>100% year-over-year spending growth sustained for 2+ consecutive years**. Steady, organic growth looks different from spending that doubles or triples every year for multiple years running.

I found **30 providers** matching this pattern, concentrated in:
- **Home health / attendant care** — the largest category by far
- **Behavioral health** — e.g., Inspired Behavioral Health (Raymondville, TX) showed per-beneficiary spending **58.7x the peer median** for psychosocial rehab services
- **Clinical labs** — GenTech Labs and HealthTrackRx showed sustained >100% YoY growth patterns
- **Emergency services** — Emergency Hospital Systems LLC (Cleveland, TX) showed per-beneficiary ER billing **7–12x the state median**

![Year-over-Year Explosive Growth Providers](charts/yoy_growth.png)

![Per-Beneficiary Spending Outliers vs Peer Median](charts/outlier_providers.png)

---

## Interesting Finding #7: Cross-Signal Analysis

The most interesting part was layering signals together. I combined four independent indicators:
1. **Billing spikes** (>300% of trailing average)
2. **Per-beneficiary outliers** (>5x the peer median)
3. **Year-over-year explosive growth** (>100% for 2+ years)
4. **Procedure concentration** (>80% of billing from one code)

**30 providers** appeared in **two or more** of these signals simultaneously. Appearing in a single signal could have many explanations. Appearing in multiple independent signals at once makes the pattern harder to dismiss.

---

## What This Doesn't Tell You

This analysis has real limitations:

- **Statistical patterns are not evidence.** A provider with unusual billing numbers might have a perfectly valid reason — they serve a uniquely complex patient population, they expanded rapidly to meet demand, or there's an administrative explanation for the data.
- **The data doesn't include clinical information.** I can see that a provider billed for a service, but not whether the service was actually performed or whether it was medically necessary.
- **COVID changed everything.** Medicaid enrollment surged starting in late 2020 due to federal policy changes. Any growth pattern from 2021–2024 could partly be explained by more people being on Medicaid, not just providers billing more.
- **I'm an analyst, not an investigator.** These are patterns in a public dataset. Any real conclusions would require chart reviews, site visits, and clinical expertise.

## What This Does Tell You

The data is public. The tools are accessible. And the patterns are there for anyone willing to look.

A single person with a laptop, a free database engine, and a few public datasets can surface spending patterns across 11 million rows and 581,000 providers that are, at minimum, worth a second look. Whether that second look happens is a different question.

---

*Analysis performed on the HHS DOGE Medicaid Provider Spending dataset (2018–2024), NPPES provider registry, and HCPCS code descriptions. All data is publicly available. All findings are statistical patterns, not conclusions about intent or wrongdoing.*
