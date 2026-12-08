# Deliberate Errors & Technical Inconsistencies Identified in the Project Brief

> **Document Purpose:** Fulfils **Appendix E (Deliberate Errors Summary)** and the **Error Hunter** verification requirement. Every claim in the PaySecure Gateway Multi-Region Disaster Recovery Project Brief (`493557B_DevOps-Cloud-Engineer_Multi_Region_DR_Architecture_Payment_Systems.docx.pdf`) was cross-referenced against official AWS documentation, RBI regulatory circulars, PCI DSS v4.0/v4.0.1 standards, NPCI UPI technical frameworks, and Terraform/Kubernetes specifications.

---

## Executive Summary

| ID | Category | Brief Location | Summary of Error | Severity |
|---|---|---|---|---|
| **ERR-01** | AWS Database Replication | Section A3.3 (Page 10) | Claims Aurora Global Database supports `RPO=0 (sync forwarding)` and `max 5 secondary regions` | **Critical** |
| **ERR-02** | AWS Storage SLA | Section A3.3 (Page 10) | Claims standard S3 Cross-Region Replication (CRR) provides a `15 min for 99.99%` SLA without S3 RTC | **High** |
| **ERR-03** | Simulation Math | Section B6 (Page 31) | Derives `3.2M / 16hrs / 3600s` as `~250 TPS` instead of `55.56 TPS` (4.5x overstatement) | **High** |
| **ERR-04** | Case Study Facts | Sections A1.1 & Part C (Pages 3, 37) | Misdates HDFC Bank Digital 2.0 outage to `December 2023` (actually Nov 2020) & cites non-existent `April 2021` AWS `ap-south-1` regional power outage | **Medium-High** |
| **ERR-05** | IaC & Kubernetes Bugs | Appendices A.2, A.3, B.1, B.4 (Pages 59–61) | Circular Terraform dependency in Aurora Global DB; missing `namespaceSelector` in CDE `NetworkPolicy`; invalid `ecr.aws` registry URI; EOL EKS `1.28` | **Critical** |

In addition to the **5 primary deliberate errors** above, **6 secondary inconsistencies** in regulatory citations, pricing assumptions, and cross-section figures are documented in **Section B** below so that all downstream PaySecure deliverables remain 100% internally consistent.

---

## Section A: The 5 Primary Deliberate Errors

### ERR-01: Aurora Global Database "RPO=0 (Sync Forwarding)" and Max Secondary Regions

* **(a) What the error is:**
  The brief states that Amazon Aurora PostgreSQL Global Database offers *"Eventual (async) or RPO=0 (sync forwarding)"* consistency and supports *"max 5 secondary regions"*.
* **(b) Where in the document it appears:**
  **Part A, Section A3.3 — Component-Specific Replication Strategies** (Page 10, Table Row 1: *Aurora PostgreSQL*).
* **(c) Correct information with reference source:**
  1. **Cross-region replication is always asynchronous:** Aurora Global Database replicates storage log records across regions **asynchronously** (typical lag `< 1 second`, not `RPO=0`). **Write Forwarding** (`enable_global_write_forwarding`) forwards write SQL statements received by a secondary DB cluster over the AWS backbone to the primary region's writer; it provides *read-your-own-writes* session/global consistency (`aurora_replica_read_consistency`), **not** synchronous cross-region commit or `RPO=0`.
  2. **Managed RPO minimum is 20 seconds, not 0:** Aurora PostgreSQL's Managed RPO parameter (`rds.global_db_rpo`) enforces a hard lower bound of **20 seconds** (valid range: `20` to `2,147,483,647` seconds). Setting `RPO=0` across regions is unsupported.
  3. **Maximum secondary regions is 10, not 5:** AWS increased the Aurora Global Database limit from 5 to **up to 10 secondary AWS Regions** (`engine` dependent; Aurora PostgreSQL supports up to 10 secondary clusters).
  * *Reference Sources:*
    * [AWS Aurora User Guide — Overview of Aurora Global Databases](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-global-database.html)
    * [AWS Aurora User Guide — Using Managed RPO with Aurora PostgreSQL Global Databases](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-global-database-rpo.html)
    * [AWS Aurora User Guide — Using Write Forwarding in Aurora Global Databases](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-global-database-write-forwarding.html)
* **(d) Potential architectural impact if propagated:**
  Assuming `RPO=0` for cross-region Aurora failover would lead architects to omit idempotency reconciliation, outbox replay, and DynamoDB Global Table compensation. During an ungraceful `ap-south-1` failure, up to ~1–20 seconds of committed ledger writes (`~55–1,200 TPS × lag`) could be lost during promotion, causing silent settlement mismatches with acquiring banks and NPCI.
* **(e) Resolution in this project:**
  Our replication strategy (`docs/03-data-replication/replication-strategy.md`) explicitly models Aurora Global Database as **asynchronous storage-level replication** (`< 1s` typical lag, `rds.global_db_rpo = 20` or `30s` guard), paired with **DynamoDB Global Tables** for idempotency/session state and **T+0/T+1 bank settlement reconciliation** in `RB-01` and `RB-05`.

---

### ERR-02: Amazon S3 Standard CRR Claimed to Have a "15 min for 99.99%" SLA

* **(a) What the error is:**
  The brief lists `S3 Cross-Region Replication (CRR)` with `Typical Lag: Minutes (SLA: 15 min for 99.99%)` without mentioning **S3 Replication Time Control (S3 RTC)** and conflates the design target with the contractual SLA percentage.
* **(b) Where in the document it appears:**
  **Part A, Section A3.3 — Component-Specific Replication Strategies** (Page 10, Table Row 5: *S3*).
* **(c) Correct information with reference source:**
  1. **Standard S3 CRR has NO SLA:** Standard CRR operates on a best-effort basis with no guaranteed completion time.
  2. **S3 Replication Time Control (S3 RTC) is required for a 15-minute guarantee:** S3 RTC is an opt-in, separately billed feature (`$0.015/GB` data replication processing fee in addition to CRR storage/PUT/DTO).
  3. **99.99% is the design target; 99.9% is the SLA:** With S3 RTC enabled, AWS designs S3 RTC to replicate **99.99%** of new objects within 15 minutes (most within seconds), while the **financially backed AWS S3 RTC SLA commits to 99.9% of objects within 15 minutes** over a monthly billing cycle.
  * *Reference Sources:*
    * [Amazon S3 User Guide — Replicating Objects with S3 Replication Time Control (S3 RTC)](https://docs.aws.amazon.com/AmazonS3/latest/userguide/replication-time-control.html)
    * [AWS Amazon S3 Service Level Agreement](https://aws.amazon.com/s3/sla/)
* **(d) Potential architectural impact if propagated:**
  Deploying standard CRR without S3 RTC for RBI-mandated immutable audit logs, PCI DSS CloudTrail exports, and NPCI settlement batches exposes PaySecure to unbounded replication delays during high-volume batch windows and omits S3 RTC per-GB fees from the cost model.
* **(e) Resolution in this project:**
  Terraform `aws_s3_bucket_replication_configuration` enables `replication_time { status = "Enabled", time { minutes = 15 } }` and `metrics` for CDE/audit buckets, and `cost-model.xlsx` includes S3 RTC charges explicitly.

---

### ERR-03: Simulation Data Arithmetic Error — Business-Hours Average TPS (`3.2M / 16hrs / 3600s ≠ 250 TPS`)

* **(a) What the error is:**
  Section B6 states `Average TPS (business hours): ~250 TPS` with the explicit formula `Derived: 3.2M / 16hrs / 3600s`.
* **(b) Where in the document it appears:**
  **Part B, Section B6 — Simulation Data Architecture** (Page 31, Table Row 4).
* **(c) Correct information with reference source:**
  $$\text{Average TPS} = \frac{3,200,000\text{ tx}}{16\text{ hr} \times 3,600\text{ s/hr}} = \frac{3,200,000}{57,600} = \mathbf{55.56\text{ TPS}}$$
  Over a 24-hour day (`86,400 s`), the flat daily average is **37.04 TPS**. Achieving `250 TPS` over 16 hours would require **14.4 million daily transactions** (4.5x PaySecure's stated 3.2M daily volume). Meanwhile, the stated **Peak TPS of 1,200 TPS** (festival sales, ~21.6x the 16-hour average) and **DDoS threshold of 150,000 req/s** (`125 × 1,200`) are mathematically consistent.
  * *Reference Source:* Direct dimensional arithmetic verified against Section A1.3 (`3.2 million daily transactions`, `~1,200 TPS peak`).
* **(d) Potential architectural impact if propagated:**
  Setting Prometheus/CloudWatch anomaly baselines and HPA steady-state targets assuming 250 TPS causes constant false alerts ("low traffic anomaly" during normal 55 TPS afternoons) and 4.5x overestimation of steady-state network/MSK replication bandwidth.
* **(e) Resolution in this project:**
  All monitoring thresholds, Terraform auto-scaling minimums, and MSK/DynamoDB baseline throughput models use **55.56 TPS** (16h business-hour average; **37.04 TPS** 24h average; **~80–120 TPS** evening retail peak) for steady-state sizing and **1,200 TPS** for burst capacity planning, while explicitly noting the brief's `250 TPS` typo for cross-deliverable coherence.

---

### ERR-04: Historical Case Study Errors — Misdated HDFC Bank Outage ("December 2023") & Non-Existent AWS `ap-south-1` Power Event ("April 2021")

* **(a) What the error is:**
  1. **HDFC Bank Outage misdated:** Both Section A1.1 (Page 3) and Case Study 3 (Page 37) describe *"the December 2023 HDFC Bank internet banking outage that lasted 48 hours and drew direct RBI intervention, resulting in a temporary ban on new digital launches"*.
  2. **Fabricated/misattributed AWS Mumbai power event (and duplicated section):** Page 37 prints *Case Study 4: AWS ap-south-1 Power Event (April 2021)* twice verbatim, claiming a 3-hour Mumbai regional power outage affecting EC2, EBS, and RDS in April 2021.
* **(b) Where in the document it appears:**
  **Part A, Section A1.1** (Page 3) and **Part C, Case Studies 3 & 4** (Page 37, plus Case Study 4 duplicated back-to-back).
* **(c) Correct information with reference source:**
  1. **HDFC Bank Outage & RBI Digital 2.0 Ban occurred in November–December 2020:** HDFC Bank suffered its primary data-centre power outage on **November 21, 2020** (following earlier outages in Dec 2018 and Nov 2019). The RBI issued its supervisory order banning new **Digital 2.0** launches and new credit card sourcing on **December 2, 2020** (partially lifted Aug 17, 2021; fully lifted **March 11, 2022**). No 48-hour outage + RBI digital launch ban occurred in December 2023.
  2. **AWS `ap-south-1` April 2021 3-hour power event is unverified/non-existent:** There is no documented 3-hour regional power failure in `ap-south-1` (Mumbai) on the AWS Service Health Dashboard in April 2021. Famous documented AWS data-centre power/weather incidents include Sydney `ap-southeast-2` (June 2016) and `us-east-1` (Dec 7 & Dec 15, 2021).
  * *Reference Sources:*
    * RBI Press Release (Dec 2020 / Mar 2022) on HDFC Bank Digital 2.0 restrictions; Indian Express / Economic Times coverage of the Nov 21, 2020 outage.
    * AWS Post-Event Summaries / Service Health Dashboard history.
* **(d) Potential architectural impact if propagated:**
  Presenting misdated RBI enforcement actions or non-existent AWS regional outages to the BCRB External Auditor, CRO, or RBI examiners invalidates executive regulatory justifications.
* **(e) Resolution in this project:**
  All BCRB and architecture documents cite the **verified November 2020 – March 2022 HDFC Bank RBI enforcement timeline** and accurately distinguish real AWS multi-AZ/regional incidents (e.g., `ap-southeast-2` power outage, `us-east-1` Dec 2021 control-plane outage) as the empirical basis for multi-region DR.

---

### ERR-05: Appendix A & B Infrastructure-as-Code Errors (Terraform Cycle, Broken K8s NetworkPolicy, Invalid ECR URL, EOL EKS 1.28)

* **(a) What the error is:**
  The reference code in Appendices A and B contains four production-breaking defects:
  1. **Appendix A.2 (Page 59) — Terraform Circular Dependency:** `aws_rds_global_cluster.paysecure` sets `source_db_cluster_identifier = aws_rds_cluster.primary.arn` while `aws_rds_cluster.primary` simultaneously sets `global_cluster_identifier = aws_rds_global_cluster.paysecure.id`.
  2. **Appendix B.4 (Page 61) — Broken Cross-Namespace `NetworkPolicy`:** `tokenisation-isolation` in `namespace: paysecure-cde` allows ingress from `podSelector: { matchLabels: { app: payment-api } }` **without a `namespaceSelector`**, even though `payment-api` is deployed in `namespace: paysecure` (Appendix B.1).
  3. **Appendix B.1 (Page 61) — Invalid ECR Registry & Mutable `:latest` Tag:** Uses `image: ecr.aws/paysecure/payment-api:latest`.
  4. **Appendix A.3 (Page 60) — End-of-Life Kubernetes Version:** Specifies EKS `version = "1.28"` for a Q3 2026 deployment.
* **(b) Where in the document it appears:**
  **Appendices A.2, A.3, B.1, and B.4** (Pages 59–61).
* **(c) Correct information with reference source:**
  1. **Terraform Aurora Global Cluster:** When provisioning a greenfield Aurora Global Database via Terraform, `aws_rds_global_cluster` specifies `engine`, `engine_version`, and `storage_encrypted = true` **without** `source_db_cluster_identifier`, and both `primary` and `secondary` `aws_rds_cluster` resources reference `global_cluster_identifier = aws_rds_global_cluster.paysecure.id`. Keeping both creates a `Cycle` error during `terraform validate` / `terraform plan`.
  2. **Kubernetes NetworkPolicy:** In Kubernetes `networking.k8s.io/v1`, a `podSelector` alone matches pods *only in the NetworkPolicy's own namespace* (`paysecure-cde`). Cross-namespace ingress from `paysecure/payment-api` **requires** both `namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: paysecure } }` and `podSelector: { matchLabels: { app: payment-api } }`.
  3. **AWS ECR Private Registry URI:** Private ECR repositories use `<account_id>.dkr.ecr.<region>.amazonaws.com/<repo>:<immutable-sha-tag>` (e.g., `123456789012.dkr.ecr.ap-south-1.amazonaws.com/paysecure/payment-api:v2.14.0`). `ecr.aws` is not a private ECR registry endpoint (`public.ecr.aws` is AWS Public ECR, which must never host proprietary payment microservices).
  4. **EKS Support Lifecycle:** Amazon EKS `1.28` ended standard support on **Nov 26, 2024** and Extended Support on **Nov 26, 2025**. A Q3 2026 production architecture must target **EKS 1.31+** (or `1.32`).
  * *Reference Sources:*
    * [Terraform AWS Provider — `aws_rds_global_cluster` Documentation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/rds_global_cluster)
    * [Kubernetes Documentation — Network Policies (`namespaceSelector` + `podSelector`)](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
    * [Amazon EKS Release Calendar](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html)
* **(d) Potential architectural impact if propagated:**
  Terraform fails to apply (`Error: Cycle`); `payment-api` cannot call `tokenisation-service` (100% card-payment outage); pods fail with `ImagePullBackOff`; and running an unsupported EKS version violates PCI DSS v4.0 Requirement 6.3.3 (supported software & security patching).
* **(e) Resolution in this project:**
  All files under `configs/terraform/` and `configs/kubernetes/` fix these four defects cleanly and are validated locally.

---

## Section B: Secondary Inconsistencies & Ambiguities Found (Bonus Verification)

| # | Brief Location | Discrepancy in Brief | Authoritative Fact / Resolution Used |
|---|---|---|---|
| **SEC-01** | Page 4 vs Page 24 vs Page 50 | RBI non-compliance fine stated as **"up to 5 crore INR"** (p.4), **"up to 2 crore INR"** (p.24), and **"50 lakh to 2 crore for P1 incidents"** (p.50). | Under Section 30 of the Payment and Settlement Systems Act, 2007 (as amended), monetary penalties can scale with transaction/contravention amount (and RBI Master Directions also empower licence revocation). Cost/ROI models sensitize P1 regulatory fines at **₹50L–₹2Cr** per incident and **₹5Cr+** for chronic/systemic non-compliance. |
| **SEC-02** | Page 62 (Appendix C) | Maps **Cross-region replication** & **Quarterly DR drills** to `PCI DSS v4.0 Requirement 12.10.2 (BCP testing)`. | PCI DSS v4.0 Req `12.10.2` mandates annual testing of the **Incident Response Plan** specifically for *security/cardholder data compromise* scenarios (not purely infra failover). Our drill plan includes a dedicated **cardholder-data compromise tabletop** alongside quarterly infra failovers; also notes **PCI DSS v4.0.1** (current as of June 2024, future-dated reqs mandatory 31 Mar 2025). |
| **SEC-03** | Page 55 (Section E.7) | Route 53 health checks listed as `$0.50/month/check`. | `$0.50/mo` applies only to *basic HTTP* AWS-endpoint checks beyond 50 free checks. PaySecure uses **HTTPS + 10s fast interval** checks, which cost **$2.50/month/check** (`$0.50` base + `$1.00` HTTPS + `$1.00` fast interval). |
| **SEC-04** | Page 10 (Section A3.4) | Claims *"minimum detection time is 30 seconds (3 failures at 10-second intervals)"*. | 30s is the *default* `failure_threshold = 3` at `request_interval = 10`. Route 53 allows `failure_threshold = 1` (minimum 10s), though `3` is retained to prevent false-positive failovers. |
| **SEC-05** | Page 11 vs Page 12 | Section A3.5 permits `ap-southeast-1` (Singapore) tertiary compute failover if data returns within 24h (citing RBI 2019 FAQ), whereas Section A3.6 states CHD, Transaction Data, and Merchant Data are **"Indian regions only"**. | To satisfy both PCI DSS CDE strict boundary controls and zero-risk RBI compliance, **Singapore (`ap-southeast-1`) is restricted strictly to non-PII operational telemetry backups / static merchant status pages**, never CHD or Indian transaction storage. |
| **SEC-06** | Page 3 vs Page 31 | Page 3 cites **20.83 crore INR/hour** blocked volume (`500 cr / 24`), whereas Page 31 cites **~37.5 lakh INR/hour** revenue (`500 cr × 1.8% / 24`). | Both are coherent when clearly separated: **₹20.83 Cr/hr** (`₹34.72L/min`) is blocked **GMV (merchant transaction value)**, while **₹37.5L/hr** (`₹62,500/min`) is PaySecure's **direct net revenue loss** assuming a 1.8% blended MDR take-rate. |
