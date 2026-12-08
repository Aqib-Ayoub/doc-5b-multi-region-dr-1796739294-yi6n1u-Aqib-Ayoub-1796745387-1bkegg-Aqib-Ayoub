# Post-DR Drill Evaluation & Audit Evidence Template

> **Usage:** Completed within **24 hours** of every monthly or quarterly DR drill, signed by the **Drill Commander** and **Compliance Officer**, and archived to `s3://paysecure-audit-worm-ap-south-1/dr-drills/YYYY/MM/` (replicated via S3 RTC to `ap-south-2`) for RBI, NPCI, and PCI DSS QSA inspection.

---

## 1. Drill Metadata & Sign-Off

| Field | Entry |
|---|---|
| **Drill ID** | `DRILL-2026-MM-XX` |
| **Drill Type & Runbook** | `[Quarterly Full Failover / Monthly Component] — [RB-XX]` |
| **Date & Window (IST)** | `YYYY-MM-DD HH:MM IST to HH:MM IST` |
| **Drill Commander** | `{Name, Title}` |
| **Execution Lead(s)** | `{Primary SRE, DBA on Rotation, Network Engineer}` |
| **Compliance Observer** | `{Compliance Officer / Internal Auditor}` |
| **Overall Verdict** | `[PASS / CONDITIONAL PASS / FAIL - ABORTED]` |

---

## 2. Quantified RPO / RTO & Performance Scorecard

| Metric | Target SLA | Observed Result | Variance | Pass/Fail |
|---|---|---|---|---|
| **Fault Injection Time (`T0`)** | — | `HH:MM:SS.sss IST` | — | — |
| **Detection Time (`MTTD`)** | `<= 30s` | `XXs` | — | `[PASS/FAIL]` |
| **Aurora Promotion Time** | `<= 60s` | `XXs` | — | `[PASS/FAIL]` |
| **DNS Convergence Time** | `<= 45s` | `XXs` | — | `[PASS/FAIL]` |
| **Full Steady-State RTO** | `<= 195s (< 5m)` | `XXs` | — | `[PASS/FAIL]` |
| **Measured RPO (Tx Lag)** | `<= 5s (< 1m)` | `X.Xs` | — | `[PASS/FAIL]` |
| **Post-Cutover P99 Latency** | `<= 220ms (< 300ms)` | `XXX ms` | — | `[PASS/FAIL]` |
| **Reconciliation Variance (INR)** | `INR 0.00` | `INR X.XX` | — | `[PASS/FAIL]` |
| **Data Residency Violation** | `0 packets` | `0 packets` | — | `[PASS/FAIL]` |

---

## 3. Chronological Event Timeline

| Time (IST) | Elapsed (`T+`) | Actor / System | Action / Observation | Verification Command Output |
|---|---|---|---|---|
| `HH:MM:SS` | `T+0s` | Chaos / Drill Script | Fault injected (`...`) | Exit code `0` |
| `HH:MM:SS` | `T+30s` | Route 53 / Alertmanager | Composite check flipped `UNHEALTHY` | PagerDuty `#INC-XXXX` |
| `HH:MM:SS` | `T+90s` | Step Functions / DBA | Aurora & Redis promoted in `ap-south-2` | `IsWriter=true` |
| `HH:MM:SS` | `T+195s` | Synthetic Probe | Full steady state verified (`200 OK`) | `0` failed synthetic tx |

---

## 4. Runbook Deviations & Action Items

| Action ID | Gap / Friction Observed | Root Cause (5-Whys Summary) | Owner | Target Due Date | Priority |
|---|---|---|---|---|---|
| `ACT-01` | `{e.g., Script X took 18s longer due to...}` | `{...}` | `{SRE}` | `YYYY-MM-DD` | `P1 / P2` |

---

## 5. Regulatory Audit Attestation (RBI / NPCI / PCI DSS Req 12.10.2)

- [ ] VPC Flow Logs & CloudTrail exports attached confirming **100% India-only (`ap-south-1` / `ap-south-2`) CHD & Transaction Data residency**.
- [ ] All simulated in-flight transactions reconciled with `₹0.00` discrepancy.
- [ ] Runbook updates committed to Git (`PR #___`) and re-validated via `validate_repo.py`.
- [ ] **Signed:** Drill Commander: `__________` | CISO / Compliance Head: `__________`
