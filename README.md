# PaySecure Gateway — Multi-Region Disaster Recovery Architecture (India-Sovereign)

> **Built by Aqib Ayoub Najar** · Track: DevOps & Cloud Engineer · Target Mandate: **Q3 2026 (`99.99%` Uptime | `RTO < 5m` | `RPO < 1m`)**

---

## Executive Summary

**PaySecure Gateway Private Limited** processes **3.2 million daily transactions** worth **₹500 Crore/day** (~$60M USD; **1,200 TPS peak**, **55.56 TPS 16h business avg**, **180 ms P99 latency**) across **45,000 active merchants** on UPI, Cards, Net Banking, Wallets, and BNPL. Operating solely within `ap-south-1` (Mumbai) leaves PaySecure at **99.92% uptime (~7.0 hours annual downtime)**, exposing the business to **₹37.50 Lakh/hour direct revenue loss** (**₹20.83 Cr/hour blocked GMV**), RBI fines up to **₹5 Crore**, and licence suspension.

This repository delivers a complete, production-ready multi-region DR architecture pairing **`ap-south-1` (Mumbai)** and **`ap-south-2` (Hyderabad)** (`15–25 ms` RTT, **100% India data residency**):
* **Recommended Production Architecture:** **Cost-Optimised Hot-Standby Active-Passive (`1.39x` spend = ₹11.12 Cr/yr)**—staying under the **1.40x Board budget ceiling**, operating cleanly with **8 platform engineers**, eliminating split-brain financial risk, and achieving **`3m 15s (195s)` real-world RTO** (`< 5m` NPCI/RBI mandate) and **`< 5s` RPO** (`< 1m` mandate) with **`+129.5%` annual ROI** (`₹4.04 Cr/yr` net economic benefit).
* **Phase-2 Scale Roadmap:** Cell-sharded **Active-Active (`1.92x` = ₹15.36 Cr/yr)** designed in full for the 2-year **3x (`₹1,500 Cr/day`)** growth trajectory.
* **Complete Operational & Compliance Suite:** **12 production runbooks (`RB-01`–`RB-12`)** with Mermaid decision trees and exact AWS CLI/`kubectl`/SQL commands, **24-row FMEA risk register**, **10-challenge BCRB stakeholder defense**, **5 deliberate project-brief errors documented**, **16-category Excel cost & ROI/VaR model**, **9 Terraform 1.5+ modules**, **Kubernetes CDE-isolated manifests**, **5 Grafana dashboards**, and **all 6 Sandbox Mode advanced topics**.

---

## Key Architecture Metrics (Cross-Deliverable Source of Truth)

| Metric | Current Single-Region (`ap-south-1`) | Recommended Hot-Standby (`ap-south-1` → `ap-south-2`) | Regulatory / Board Mandate |
|---|---|---|---|
| **Uptime SLA / Downtime** | `99.92%` (`~7.0 hrs/yr`) | **`99.992%` (`~42 min/yr`)** | `99.99%` (`<= 52.6 min/yr`) |
| **End-to-End RTO** | `4–24 hours` (manual) | **`3 min 15 sec (195s)`** | `< 5 min` (NPCI) / `< 4 hrs` (RBI) |
| **Effective RPO** | Hours–24h | **`< 5 seconds`** (`< 1s` Aurora/DDB typical) | `< 1 min` (near-zero RBI) |
| **End-to-End P99 Latency** | `180 ms` | **`180 ms` normal / `~188 ms` DR** | `< 300 ms` (NPCI UPI ceiling) |
| **Annual Infra + Ops Spend** | `₹8.00 Cr/yr` (`1.00x`) | **`₹11.12 Cr/yr` (`1.39x`)** | `<= 1.40x` (`₹11.20 Cr/yr`) |
| **Data Residency (CHD/Tx/Merchant)** | `ap-south-1` (India) | **`ap-south-1` ↔ `ap-south-2` (100% India)** | India-Only (RBI / PCI DSS) |

---

## Repository Index & Deliverables

| # | Deliverable | Primary Artifacts |
|---|---|---|
| **1** | **Current-State Architecture** | [current-architecture.md](docs/01-current-state/current-architecture.md) · [architecture-diagram.drawio](docs/01-current-state/architecture-diagram.drawio) · [architecture-diagram.png](docs/01-current-state/architecture-diagram.png) |
| **2** | **Multi-Region Architecture Design** | [active-passive-design.md](docs/02-multi-region-design/active-passive-design.md) · [active-active-design.md](docs/02-multi-region-design/active-active-design.md) · [comparison-matrix.md](docs/02-multi-region-design/comparison-matrix.md) · [active-passive-diagram.png](docs/02-multi-region-design/active-passive-diagram.png) · [active-active-diagram.png](docs/02-multi-region-design/active-active-diagram.png) |
| **3** | **Data Replication Strategy** | [replication-strategy.md](docs/03-data-replication/replication-strategy.md) · [sequence-diagrams.md](docs/03-data-replication/sequence-diagrams.md) |
| **4** | **DNS Failover & Health Checks** | [dns-failover-design.md](docs/04-dns-failover/dns-failover-design.md) · [health-check-config.yaml](docs/04-dns-failover/health-check-config.yaml) · [route53-config.json](docs/04-dns-failover/route53-config.json) · [failover-timing-diagram.md](docs/04-dns-failover/failover-timing-diagram.md) |
| **5** | **12 Disaster Scenario Runbooks** | [RB-01](docs/05-runbooks/RB-01-complete-primary-region-failure.md) · [RB-02](docs/05-runbooks/RB-02-database-corruption.md) · [RB-03](docs/05-runbooks/RB-03-dns-poisoning-failure.md) · [RB-04](docs/05-runbooks/RB-04-kafka-cluster-failure.md) · [RB-05](docs/05-runbooks/RB-05-network-partition-split-brain.md) · [RB-06](docs/05-runbooks/RB-06-cryptographic-key-compromise.md) · [RB-07](docs/05-runbooks/RB-07-ddos-attack-payment-api.md) · [RB-08](docs/05-runbooks/RB-08-third-party-npci-upi-outage.md) · [RB-09](docs/05-runbooks/RB-09-certificate-expiry-tls-failure.md) · [RB-10](docs/05-runbooks/RB-10-single-az-power-failure.md) · [RB-11](docs/05-runbooks/RB-11-ransomware-attack-infrastructure.md) · [RB-12](docs/05-runbooks/RB-12-cascading-microservice-failure.md) |
| **6** | **Cost Analysis & ROI Model** | [cost-model.xlsx](docs/06-cost-analysis/cost-model.xlsx) · [cost-summary.md](docs/06-cost-analysis/cost-summary.md) · [roi-analysis.md](docs/06-cost-analysis/roi-analysis.md) |
| **7** | **Data Sovereignty & Compliance** | [compliance-matrix.md](docs/07-data-sovereignty/compliance-matrix.md) · [data-flow-diagrams.md](docs/07-data-sovereignty/data-flow-diagrams.md) |
| **8** | **Annual DR Drill Plan** | [annual-drill-plan.md](docs/08-dr-drill-plan/annual-drill-plan.md) · [drill-success-criteria.md](docs/08-dr-drill-plan/drill-success-criteria.md) · [post-drill-template.md](docs/08-dr-drill-plan/post-drill-template.md) |
| **9** | **BCRB, FMEA & Deliberate Errors** | [bcrb-presentation.pdf](docs/bcrb-presentation.pdf) · [bcrb-defense.md](docs/bcrb-defense.md) · [fmea-analysis.md](docs/fmea-analysis.md) · [deliberate-errors-found.md](docs/deliberate-errors-found.md) |
| **10** | **Sandbox Mode Advanced Topics** | [Chaos Engineering](docs/09-advanced-sandbox/chaos-engineering-design.md) · [Multi-Cloud AWS+GCP](docs/09-advanced-sandbox/multi-cloud-dr-strategy.md) · [Failover Decision Engine](docs/09-advanced-sandbox/automated-failover-decision-engine.md) · [Zero-Downtime Migration](docs/09-advanced-sandbox/zero-downtime-region-migration.md) · [Financial VaR Model](docs/09-advanced-sandbox/financial-var-model.md) · [Cost Optimisation](docs/09-advanced-sandbox/cost-optimisation-deep-dive.md) |
| **11** | **IaC, Kubernetes & Monitoring** | [Terraform (9 modules)](configs/terraform/) · [Kubernetes & CDE NetworkPolicies](configs/kubernetes/) · [Monitoring & 5 Grafana Dashboards](configs/monitoring/) |
| **12** | **Automation & Validation Scripts** | [Failover Scripts](scripts/failover/) · [Health Check Probes](scripts/health-checks/) · [DR Drill & Repo Validator](scripts/dr-drill/) |

---

## Local Verification & Quick-Start

Run the automated repository validator (verifies word counts, YAML/JSON/XML/XLSX syntax, and runbook completeness) and dry-run DR probes:

```bash
python3 scripts/dr-drill/validate_repo.py
python3 scripts/health-checks/dr_readiness_check.py --simulate-healthy
python3 scripts/health-checks/synthetic_tx_probe.py --dry-run
python3 scripts/dr-drill/drill_runner.py --month 12 --dry-run
```
