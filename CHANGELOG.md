# Changelog

All notable additions and revisions to the **PaySecure Gateway Multi-Region Disaster Recovery Architecture (`doc-5b-multi-region-dr`)** are documented in this file.

## [1.0.0] — 2026-12-08

### Added
- **Current-State Baseline (`docs/01-current-state/`):** Complete Draw.io + PNG architecture diagram and 1,200+ word baseline documentation covering all 12 microservices, `db.r6g.2xlarge` Aurora cluster, DynamoDB, ElastiCache, 6-broker MSK, VPC `10.10.0.0/16`, PCI DSS CDE boundaries, and 5 single points of failure.
- **Multi-Region Designs (`docs/02-multi-region-design/`):** Draw.io + PNG diagrams and 2,000+ word deep-dives for both **Active-Passive Hot-Standby (`1.39x`, recommended)** and **Active-Active Cell-Sharded (`1.92x`, Phase-2)**, plus a 10-dimension quantified comparison matrix.
- **Data Replication Strategy (`docs/03-data-replication/`):** Component-level replication architecture (Aurora Global DB, DynamoDB Global Tables, ElastiCache Global Datastore, MSK Replicator, S3 CRR + S3 RTC), CAP/PACELC analysis, latency budget calculations (`180ms + 0ms < 300ms`), and 6 Mermaid sequence diagrams.
- **DNS Failover Specification (`docs/04-dns-failover/`):** Route 53 calculated composite health checks, `30s` TTL rationale, validated `health-check-config.yaml` and `route53-config.json`, and Gantt timing proof (`195s = 3m 15s` real-world RTO).
- **12 Disaster Recovery Runbooks (`docs/05-runbooks/RB-01`..`RB-12`):** Full 10-section production runbooks with 18–30 steps each, Mermaid decision trees, exact AWS CLI/`kubectl`/SQL commands, adapted notification templates, and PIR checklists.
- **Cost & ROI Model (`docs/06-cost-analysis/`):** Formula-driven 3-sheet Excel workbook (`cost-model.xlsx`) across 16 service categories and 6 architecture columns, plus `cost-summary.md` and `roi-analysis.md` (`+129.5%` ROI, 1.39x budget compliance).
- **Data Sovereignty & Compliance (`docs/07-data-sovereignty/`):** Clause-level mapping across all 6 data categories (RBI Master Direction, RBI Data Localisation, PCI DSS v4.0/4.0.1, NPCI UPI, SEBI, IT Act Sec 43A, DPDP Act 2023) + Mermaid residency proofs.
- **Annual DR Drill Plan (`docs/08-dr-drill-plan/`):** 12-month progressive calendar (4 quarterly full + 8 monthly component + 52 weekly automated checks), objective pass/fail criteria, and audit evidence template.
- **BCRB Defense, FMEA & Deliberate Errors (`docs/`):** All 10 BCRB challenge answers (`bcrb-defense.md`), 24-row FMEA register (`fmea-analysis.md`), and full audit of the 5 deliberate project-brief errors + 6 secondary discrepancies (`deliberate-errors-found.md`).
- **All 6 Sandbox Mode Advanced Topics (`docs/09-advanced-sandbox/`):** Chaos Engineering, Multi-Cloud AWS+GCP, Automated Failover Decision Engine, Zero-Downtime Migration, Financial VaR Model, and FinOps Cost Optimisation Deep-Dive.
- **Infrastructure as Code, Kubernetes, Monitoring & Scripts (`configs/`, `scripts/`):** 9 Terraform 1.5+ modules (fixing Appendix A.2 circular dependency & A.3 EOL EKS 1.28), Kubernetes manifests (fixing B.1 ECR URI & B.4 cross-namespace CDE `NetworkPolicy`), Prometheus/CloudWatch/Synthetic rules, 5 Grafana JSON dashboards, and failover/health/validation scripts.
