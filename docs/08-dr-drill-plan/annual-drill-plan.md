# Annual Disaster Recovery (DR) Drill Plan — PaySecure Gateway

> **Deliverable 8:** 12-Month Progressive DR Drill Calendar covering **4 Quarterly Full-Failover Drills**, **12 Monthly Component Drills** (8 component + 4 full = 12 monthly events), and **52 Weekly Automated Verification Checks**, satisfying **RBI Master Direction**, **SEBI Technology Risk Management (semi-annual full DR drills)**, **NPCI UPI Technical Standards**, and **PCI DSS v4.0 Requirement 12.10.2** (continuous `< 90-day` audit evidence).

---

## 1. Drill Philosophy & Progressive Complexity Escalation

Untested disaster recovery plans fail when needed most—as demonstrated by the June 2018 Visa European outage. However, executing an unannounced mid-day failover on Day 1 introduces unacceptable risk to `₹500 Crore/day` in live merchant transactions. PaySecure resolves this tension through a **three-tier progressive drill cadence**:

1. **Tier 1 — 52 Weekly Automated Verification Checks (Every Sunday 02:00 IST, Non-Disruptive):**
   * Executed automatically by `scripts/health-checks/dr_readiness_check.py` + weekly **Aurora PITR Restore-and-Checksum Validation** on an isolated clone in `ap-south-2`.
   * Proves continuous recoverability, `< 1s` replication lag, IAM/Terraform drift `== 0`, valid TLS certificates (`> 30d`), and KMS MRK integrity every 7 days—archived to immutable `S3 Object Lock` for auditors.
2. **Tier 2 — 8 Monthly Component Drills (Months 1, 2, 4, 5, 7, 8, 10, 11):**
   * Targets individual stateful or control-plane components (`Aurora AZ`, `ElastiCache`, `Route 53`, `EKS nodes`, `KMS rotation`, `MSK rebuild`, `S3 RTC`, `Chaos cascading failure`) during low-traffic maintenance windows (`15–60 min`) with strict automated abort criteria.
3. **Tier 3 — 4 Quarterly Full-Region Failover Drills (Months 3, 6, 9, 12 — Progressive Traffic Escalation):**
   * **Q1 (Month 3 — Sunday 03:00 IST, ~15 TPS):** Full `ap-south-1` → `ap-south-2` cutover during lowest traffic window + **PCI DSS Req 12.10.2 CDE Compromise Tabletop**.
   * **Q2 (Month 6 — Saturday 08:00 IST, ~60 TPS):** Full regional failover during moderate weekend retail traffic; validates RDS Proxy + Karpenter warm scaling.
   * **Q3 (Month 9 — Weekday Off-Peak 06:00 IST, ~110 TPS + Merchant Pre-Notice):** Simulates realistic weekday banking settlement readiness + **PCI DSS Req 12.10.2 Key Compromise Tabletop**.
   * **Q4 (Month 12 — Weekday Business Hours 14:30 IST, ~350–500 TPS, Unannounced GameDay):** Full-company live business-hours cutover proving production resilience under real merchant load, automated Step Functions orchestration, and `<= 3m 15s` RTO.

---

## 2. Complete 12-Month DR Drill Calendar

| Month | Drill Type | Scenario & Runbook Exercised | Scheduled Window (IST) | Expected Traffic Load | Impact Window | Participants | Key Validation Objective |
|---|---|---|---|---|---|---|---|
| **Month 1** | **Component** | Aurora single-AZ writer failover (`RB-10`) + RDS Proxy reconnect | Sun 03:00 | ~15 TPS | **30 min** | Platform team, DBA on rotation | Multi-AZ failover `< 60s`, `RPO = 0`, zero connection pool leaks |
| **Month 2** | **Component** | ElastiCache Global failover + MSK Kafka 2-broker recovery (`RB-04`) | Sun 03:00 | ~15 TPS | **45 min** | Platform team, Data Eng | Redis promotion `< 40s`, Kafka `OfflinePartitions == 0`, outbox replay `0` loss |
| **Month 3 (Q1)** | **Full Failover** | Complete `ap-south-1` → `ap-south-2` failover (`RB-01`) + **PCI 12.10.2 Tabletop** | **Sun 03:00** | ~15 TPS | **2 hours** | All engineering + CTO/CRO/Compliance | E2E RTO `<= 3m 15s`, RPO `< 5s`, zero foreign data transit (`VPC Flow Logs`) |
| **Month 4** | **Component** | Route 53 DNS failover only (`RB-03` / `health-check-config.yaml`) | Sun 03:30 | ~18 TPS | **15 min** | Platform + Networking | Composite health check flips `< 30s`, DNS convergence `< 45s` |
| **Month 5** | **Component** | EKS worker node termination (`33%` nodes) + pod rescheduling (`RB-10`) | Sun 03:00 | ~18 TPS | **30 min** | Platform team | Pods reschedule `< 30s`, `PDB minAvailable=75%`, Tx error rate `< 0.1%` |
| **Month 6 (Q2)** | **Full Failover** | Complete `ap-south-1` → `ap-south-2` failover (`RB-01` + `RB-02` PITR check) | **Sat 08:00** | ~60 TPS | **2 hours** | All engineering + Management | Warm EKS nodes absorb 60 TPS immediately; Karpenter bursts cleanly |
| **Month 7** | **Component** | Emergency KMS MRK rotation + TLS ACM cert renewal (`RB-06`, `RB-09`) | Sun 03:00 | ~18 TPS | **30 min** | Security Lead + Platform | Dual-key envelope rotation `0` downtime; TLS 1.3 handshake continuity |
| **Month 8** | **Component** | MSK Kafka cluster rebuild from MSK Replicator (`RB-04`) | Sun 02:30 | ~15 TPS | **1 hour** | Platform + Data Eng | Rebuilt cluster syncs consumer offsets; `0` duplicate webhooks |
| **Month 9 (Q3)** | **Full Failover** | Complete region failover (`RB-01`) + **PCI 12.10.2 Ransomware Tabletop (`RB-11`)** | **Wed 06:00** | ~110 TPS | **2 hours** | All engineering + Merchants notified | Weekday bank VPNs (NPCI/Acquirers) cut over cleanly `< 3m 15s` |
| **Month 10** | **Component** | S3 CRR + S3 RTC 15-min SLA validation + WORM Object Lock audit | Tue 04:00 | ~20 TPS | **15 min** | Platform + Compliance | 99.9%+ test objects replicate `< 15m`; delete markers blocked |
| **Month 11** | **Component** | Cascading `fraud-detection` failure + Chaos Engineering suite (`RB-12`) | Thu 05:00 | ~45 TPS | **45 min** | All engineering | Istio `40ms` circuit breaker + `FRAUD_ML_BYPASS` prevent 42% cascade |
| **Month 12 (Q4)** | **Full Failover** | Complete unannounced region failover during business hours (`RB-01`) | **Tue 14:30** | **~350–500 TPS** | **2 hours** | **Full company drill** | Business-hours live load absorbed `< 3m 15s` RTO, `< 5s` RPO, `0` INR loss |

---

## 3. Satisfying PCI DSS 90-Day Evidence & RBI Semi-Annual Rules (BCRB Challenge 6)

Suppose a PCI DSS QSA assessor or RBI inspector visits in **Month 5** (between Month 3 Q1 and Month 6 Q2 full drills) and demands evidence of DR & Incident Response testing within the preceding **90 days**:
1. **Month 3 Full-Failover Drill + PCI 12.10.2 Tabletop** occurred `~60 days` prior (`< 90 days`), complete with signed timestamps, RPO/RTO metrics, and QSA tabletop attendance logs.
2. **Month 4 (DNS Failover, `~30 days` prior)** and **Month 5 (EKS Node Failure, `< 30 days` prior)** component drills provide active operational test evidence within the trailing **30 days**.
3. **Weekly Automated DR Readiness Checks (`52/year`)** + **Weekly Aurora PITR Restore Tests** provide **< 7-day-old cryptographic proof** of database recoverability, replication lag health, and India-only data residency (`S3 Object Lock` evidence bundle).

---

## 4. Roles, Safety Guardrails & Abort Policy

### 4.1 Drill Roles
* **Drill Commander (`VP Engineering` or `Senior Platform SRE`):** Holds ultimate Go/No-Go and Abort authority; never runs manual CLI commands so situational awareness stays 100% clear.
* **Execution Lead (`Primary On-Call SRE` + `DBA on Rotation`):** Executes the target runbook (`RB-01`–`RB-12`) verbatim as written, validating command accuracy and timing SLAs.
* **Observer / Scribe (`Compliance Officer` / `Secondary SRE`):** Logs exact second-by-second UTC/IST timestamps, captures Grafana screenshots, and records runbook friction points for Post-Drill Review.

### 4.2 Mandatory Abort Criteria (Immediate Rollback Triggered If Any Breached)
Every live production drill must **immediately abort and execute the runbook's Section 9 Rollback Procedure** if:
1. Live merchant payment API 2xx success rate drops below **`99.5%`** for `> 60 seconds` outside the planned `<= 3m 15s` cutover window.
2. End-to-end P99 transaction latency exceeds **`300 ms`** (NPCI UPI ceiling) for `> 90 seconds` post-cutover.
3. Any ledger invariant mismatch (`debit != credit`) or duplicate NPCI `RRN` appears in real-time monitoring.
4. Cross-region replication lag exceeds **`60 seconds`** without draining within `2 minutes`.

---

## 5. Metrics Tracked Across All 52 Weekly & 12 Monthly Exercises

* **Measured RTO (`T_recovery - T_fault_injected`)** vs. `< 3m 15s` internal target (`< 5m` hard SLA).
* **Measured RPO (`Last replicated tx timestamp` vs. `Fault timestamp`)** vs. `< 5s` target (`< 1m` hard SLA).
* **Runbook Accuracy Score:** % of commands executed verbatim without manual flag edits (target `100%`).
* **Mean Time to Detect (MTTD):** Time from fault injection to PagerDuty/Route 53 trigger (target `<= 30s`).
* **Reconciliation Accuracy:** % of in-flight test transactions reconciled with `₹0` discrepancy (target `100%`).
* **Action Item Closure SLA:** P1 drill gaps fixed within `7 days`; P2 gaps within `30 days`.
