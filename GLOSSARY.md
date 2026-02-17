# Glossary

Plain-English definitions for the healthcare terms used in this project.

---

## Core Concepts

**Medicaid** — Government health insurance for low-income people. Funded jointly by federal and state governments, run by each state. Texas Medicaid covers ~5M people (mostly children, pregnant women, elderly, and disabled).

**Claim** — A bill submitted to Medicaid for a service. When a doctor sees a patient, they submit a claim saying "I did X for patient Y, pay me $Z." One patient visit can generate multiple claims (one per procedure).

**Beneficiary** — A person enrolled in Medicaid (i.e., a patient). When we say "100 unique beneficiaries," that means 100 different patients.

**Total Paid** — The dollar amount Medicaid actually paid for a claim. This is what taxpayers fund.

---

## Providers

**NPI (National Provider Identifier)** — A unique 10-digit ID assigned to every healthcare provider in the US. Think of it like a Social Security number but for doctors, hospitals, and clinics. Example: Texas Children's Hospital = 1477643690.

**Billing Provider** — The entity that submits the bill to Medicaid. Usually an organization (hospital, clinic, home health agency). This is who gets paid.

**Servicing Provider** — The individual who actually performed the service (the doctor, nurse, or therapist who saw the patient). Often different from the billing provider — e.g., a doctor works at a hospital, the hospital bills Medicaid, the doctor is the servicing provider.

**Entity Type** — Whether a provider is a person or an organization:
- **Type 1 (Individual)** — A single person: doctor, nurse, therapist
- **Type 2 (Organization)** — A hospital, clinic, group practice, home health agency

**NPPES (National Plan and Provider Enumeration System)** — The federal registry of all healthcare providers. Contains names, addresses, specialties, and NPI numbers. This is where we look up who a provider is.

**Taxonomy Code** — A code that classifies a provider's specialty. Examples:
- `208000000X` = Pediatrics (children's doctor)
- `251E00000X` = Home Health Aide Agency
- `261QA1903X` = Acute Care Hospital
- `1223G0001X` = General Practice Dentist
- `291U00000X` = Clinical Laboratory

**Deactivated NPI** — A provider whose NPI has been turned off (they closed, retired, or had it revoked). If a deactivated NPI is still billing Medicaid, that's a red flag.

---

## Procedure Codes

**HCPCS (Healthcare Common Procedure Coding System)** — The coding system used to identify medical services on claims. Pronounced "hick-picks." Every service has a code.

**HCPCS Level II Codes** — Alphanumeric codes (A0000-V9999) for supplies, equipment, and non-physician services. These are public and included in our data. Examples below.

**CPT Codes** — Numeric codes (00100-99499) for physician services (office visits, surgeries, etc.). Owned by the AMA, so we don't have their descriptions. You'll see them as bare numbers like `99213` or `99284`.

### Common Codes in This Dataset

| Code | What It Is | Plain English |
|------|-----------|---------------|
| **S5125** | Attendant care, per 15 min | A home health aide helping someone with daily activities (bathing, dressing, eating). Billed in 15-minute increments. |
| **T1000** | Private duty nursing | A nurse providing one-on-one care in a patient's home, usually for medically fragile patients. |
| **T1015** | Clinic service | A visit to an outpatient clinic (catch-all code for clinic-based services). |
| **T1019** | Personal care, per 15 min | Similar to S5125 — help with daily living activities, billed per 15 minutes. |
| **H2016** | Community support, per diem | Day program services for people with intellectual/developmental disabilities. Per diem = per day. |
| **H2017** | Psychosocial rehab, per 15 min | Mental health rehabilitation — helping someone with a mental illness develop coping and social skills. |
| **T1017** | Targeted case management | Coordinating care for a patient — connecting them to services, following up on treatment plans. |
| **T2016** | Habilitation residential waiver, per diem | Room and board in a group home for people with disabilities, paid per day. |
| **T2026** | Special childcare waiver, per day | Specialized daycare for children with disabilities. |
| **99213** | Office visit, established patient (low complexity) | A routine doctor's appointment. |
| **99284** | ER visit, high severity | An emergency room visit for a serious problem. |
| **99285** | ER visit, highest severity | An emergency room visit for a life-threatening problem. |
| **A0427** | ALS emergency transport | Ambulance ride with advanced life support (paramedics, IV, cardiac monitoring). |
| **A0431** | Rotary wing air transport | Helicopter ambulance. ~$2,500 per trip. |
| **G0378** | Hospital observation, per hour | Keeping a patient in the hospital for monitoring without formally admitting them. |
| **U0003** | COVID-19 test, high throughput | COVID-19 lab test processed in bulk during the pandemic. |
| **D2392** | Dental restoration (resin-based composite) | A tooth-colored dental filling. |

---

## Fraud-Related Terms

**Billing Spike** — When a provider's monthly billing suddenly jumps far above their historical average. Could be legitimate (new contract, seasonal surge) or fraudulent (phantom billing).

**Per-Beneficiary Outlier** — A provider charging far more per patient than their peers for the same service. If the average dentist bills $200/patient for fillings but one bills $2,000, that's an outlier.

**Procedure Concentration** — When a provider bills almost exclusively for one code. A home health agency billing 95% for S5125 is normal. A general clinic billing 95% for one code is suspicious.

**Billing Mill** — A fraudulent operation that submits high volumes of claims, often for services never provided. May use stolen NPIs.

**Ghost Clinic** — A clinic that exists on paper but provides few or no real services. Bills Medicaid using the NPIs of real doctors who may not know their identity is being used.

**Phantom Billing** — Billing for services that were never performed.

**Upcoding** — Billing for a more expensive service than what was actually provided. Example: billing a 99285 (highest-severity ER visit) when the patient had a minor issue (should be 99283).

**Impossible Distance** — When the billing provider is in one location (e.g., Houston) but the servicing provider is registered far away (e.g., Las Vegas). Either the doctor is commuting across state lines daily, or something is wrong.

**Deactivated NPI Billing** — Claims submitted under an NPI that has been officially deactivated. Like using a canceled driver's license.

---

## Policy Terms

**FFCRA (Families First Coronavirus Response Act)** — A 2020 federal law that gave states extra Medicaid funding on the condition they stop disenrolling beneficiaries during COVID-19. This caused Medicaid enrollment (and spending) to roughly double in many states, including Texas.

**Continuous Enrollment** — The FFCRA requirement that states keep people on Medicaid even if they would normally lose eligibility (e.g., income increased). This lasted from March 2020 to March 2023.

**Medicaid Unwinding** — The process of re-checking eligibility for everyone who was kept on Medicaid during the continuous enrollment period. Started April 2023, which is why you see spending start to level off in 2024.

---

## Data Terms

**Parquet** — A compressed file format for large datasets. The raw Medicaid spending data is a 2.9GB parquet file with 227M rows.

**ClickHouse** — The database we use for fast analytical queries. Optimized for counting and summing large datasets.

**DuckDB** — A lightweight database used for the initial data filtering (extracting Texas from the national dataset).

**Grain** — The level of detail in a table. Our spending table's grain is: one row per billing provider + servicing provider + HCPCS code + month. So if one doctor billed for 3 different procedures in January, that's 3 rows.
