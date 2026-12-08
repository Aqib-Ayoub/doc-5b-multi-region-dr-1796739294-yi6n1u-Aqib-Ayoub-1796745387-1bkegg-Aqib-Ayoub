# Multi-Region Architecture Comparison Matrix & Final Recommendation

> **Scope:** Quantified 10-dimension comparison across **Active-Active (Cell-Sharded)**, **Hot-Standby Active-Passive (Standard 1.70x)**, and **Cost-Optimised Hot-Standby Active-Passive (1.39x Recommended)**, aligned to Section B6 simulation constants (`3.2M tx/day`, `500 Cr/day`, `1,200 Peak TPS`, `₹8.00 Cr/yr` baseline, `8` platform engineers).

---

## 1. Quantified 10-Dimension Comparison Matrix

| # | Evaluation Dimension | Current Single-Region (`ap-south-1` Baseline) | Active-Passive: Standard Hot-Standby | **Active-Passive: Cost-Optimised Hot-Standby (Recommended)** | Active-Active: Cell-Sharded Multi-Region |
|---|---|---|---|---|---|
| **1** | **RTO (Recovery Time Objective)** | **4–24 hours** (manual cold rebuild; fails 5m mandate) | **2m 45s – 3m 00s** (pre-scaled 24 nodes; 30s detect + 60s DB + 30s DNS TTL) | **3m 15s (195s)** (6 warm nodes handle avg load immediately; 45–90s Karpenter burst to 1,200 TPS; **< 5m mandate**) | **< 15 seconds** (50% traffic unaffected; failed cell shifts in 10s TTL + 15s drain; Aurora cell failover < 60s) |
| **2** | **RPO (Recovery Point Objective)** | **Hours to 24h** (snapshot interval; fails 1m mandate) | **< 1s – 5s** (`< 1s` Aurora Global DB async + `< 1s` DDB Global; capped `< 20s` via Managed RPO) | **< 1s – 5s** (identical async Aurora storage + DDB Global Tables; **< 1m mandate**) | **0s – < 1s** (DDB Global `< 1s`; Aurora cell local 3-AZ quorum `RPO=0`, regional loss `< 1s`) |
| **3** | **Annual Infrastructure Cost** | **₹8.00 Cr/yr** (`1.00x`, ~₹66.67L/mo) | **₹13.60 Cr/yr** (`1.70x`, ~₹113.3L/mo; **exceeds 1.4x board cap**) | **₹11.12 Cr/yr** (`1.39x`, ~₹92.7L/mo; **within 1.40x ₹11.20 Cr board cap**) | **₹15.36 Cr/yr** (`1.92x`, ~₹128.0L/mo; **exceeds 1.4x board cap by ₹4.16 Cr**) |
| **4** | **Projected Annual Uptime & Max Downtime** | **99.92%** (`~7.0 hrs/yr` actual downtime) | **99.995%** (`~26 min/yr` projected; **passes 99.99%**) | **99.992%** (`~42 min/yr` projected; **passes 99.99% ≤ 52.6 min**) | **99.998%** (`~10.5 min/yr` projected; **exceeds 99.99%**) |
| **5** | **Architectural Complexity (1–10 Scale)** | **3 / 10** (single cluster, zero replication logic) | **6 / 10** (unidirectional async replication, Step Functions failover) | **6.5 / 10** (unidirectional replication + Karpenter burst automation + RI scheduling) | **9.5 / 10** (cell sharding, bi-dir MSK, HLC ordering, split-brain quorum, Saga recon) |
| **6** | **Data Consistency Model** | **Strong ACID** (single Aurora writer) | **Strong ACID** in primary + **Eventual (`< 1s`)** in standby; zero dual-writer conflicts | **Strong ACID** in primary + **Eventual (`< 1s`)** in standby; zero dual-writer conflicts | **Strong per-Cell** (Cell-Sharded) or **Eventual / +35ms Write Forward**; DDB LWW conflict guard required |
| **7** | **P99 Latency Impact (NPCI 300ms Ceiling)** | **180 ms** baseline (`120 ms` margin) | **180 ms** normal (`+0 ms`); **~188 ms** post-failover (`112 ms` margin) | **180 ms** normal (`+0 ms`); **~188 ms** post-failover (`+15 ms` for 60s during burst ramp) | **180 ms** (Cell-Sharded) or **215 ms** (Write-Forwarded; `85 ms` margin) |
| **8** | **Operational Burden (8 Platform Engineers)** | **12 hrs/wk** reactive toil (`~3.8%` of 320 eng-hrs/wk) | **18 hrs/wk** (`~5.6%` toil; sustainable for 8 engineers) | **20 hrs/wk** (`~6.25%` toil; **sustainable for 8 engineers**) | **42–56 hrs/wk** (`~15–18%` toil; **unsustainable** — requires 12–14 platform engineers) |
| **9** | **Split-Brain Financial Exposure (3m Partition)** | **₹0** (single region) | **₹0** (single-writer Aurora + fenced standby promotion) | **₹0** (single-writer Aurora + fenced standby promotion) | **₹1.01 Cr – ₹1.69 Cr** gross duplicate exposure at 1,200 TPS peak (`3–5%` retry) before T+0 auto-reversal |
| **10** | **Regulatory & Audit Approval Friction** | **Non-Compliant** (fails RBI DR mandate) | **Low Friction** (clean single-writer audit narrative, 100% India residency) | **Low Friction** (clean single-writer audit narrative, 100% India residency, 90-day drill evidence) | **Moderate-High Friction** (requires RBI/QSA justification for LWW conflict resolution & split-brain fencing) |

---

## 2. Mathematical Trade-Off Justification

### 2.1 Cost-to-Risk Efficiency (`Net Value Saved per Crore Spent`)
* **Annual Downtime Exposure Eliminated:** Moving from `99.92%` (`7.0 hrs/yr`) to `99.99%` (`≤ 0.87 hrs/yr`) eliminates **6.13 hours/year** of outage exposure:
  * Direct Revenue Saved: $6.13\text{ hrs} \times ₹37.5\text{L/hr} = \mathbf{₹2.30\text{ Cr/yr}}$
  * Avoided RBI P1 Fines + SLA Credits + Merchant Churn: **₹2.50 Cr – ₹6.00+ Cr/yr** (plus avoiding existential **licence suspension** on ₹500 Cr/day GMV).
* **Marginal Incremental Spend:**
  * **Cost-Optimised Hot-Standby (`1.39x`):** Adds **`₹3.12 Cr/yr`** over baseline, delivering full RBI/NPCI compliance (`RTO 3m 15s < 5m`, `RPO < 5s < 1m`), zero split-brain risk, and immediate positive ROI when regulatory fine avoidance is included (`> 150%` risk-adjusted ROI).
  * **Active-Active (`1.92x`):** Adds **`₹7.36 Cr/yr`** (`+₹4.24 Cr/yr` incremental over Hot-Standby) strictly to shave RTO from `195s` to `15s`—yielding only `~₹1.88L` of per-incident revenue difference while introducing split-brain risk and requiring `+4–6` SRE hires (`+₹1.8 Cr/yr` payroll).

---

## 3. Final Board Recommendation (Two-Phase Strategy)

1. **Immediate Q3 2026 Implementation — Cost-Optimised Hot-Standby Active-Passive (`1.39x`, ₹11.12 Cr/yr):**
   * Meets **100% of RBI Master Direction, NPCI UPI (`< 5m` RTO, `99.95%+` / `99.99%` target), and PCI DSS v4.0** requirements.
   * Stays strictly under the **1.40x (`₹11.20 Cr/yr`) board budget cap**.
   * Eliminates split-brain financial risk completely and operates cleanly within the capacity of **8 platform engineers**.
2. **2027–2028 Evolution Trigger — Cell-Sharded Active-Active (`1.92x`, ₹15.36 Cr/yr):**
   * Triggered automatically when daily volume crosses **2x baseline (`~6.4M tx/day` / `₹1,000 Cr/day`)** en route to the 2-year **3x (`₹1,500 Cr/day`)** projection, paired with expanding the platform engineering team from **8 → 14 engineers**.
