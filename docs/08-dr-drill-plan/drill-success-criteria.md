# DR Drill Success Criteria & Scoring Rubric

> **Purpose:** Objective Pass/Fail thresholds for all **4 Quarterly Full-Failover Drills**, **8 Monthly Component Drills**, and **52 Weekly Automated Verification Checks** (`scripts/dr-drill/drill_runner.py`).

---

## 1. Quantitative Pass / Fail Gates (Mandatory Criteria)

| Metric | Target (Excellent) | Pass Threshold (RBI/NPCI Compliant) | Automatic Fail / Abort Trigger |
|---|---|---|---|
| **Mean Time to Detect (MTTD)** | `<= 30 seconds` | `<= 60 seconds` | `> 120 seconds` |
| **End-to-End RTO (Full Region Failover)** | `<= 3 min 15 sec (195s)` | `<= 4 min 30 sec` (`< 5m` NPCI) | `> 5 min 00 sec` |
| **Effective RPO (Data Loss Window)** | `<= 5 seconds` | `<= 30 seconds` (`< 1m` RBI) | `> 60 seconds` |
| **Transaction Success Rate Post-Cutover** | `>= 99.9%` within 60s | `>= 99.5%` within 90s | `< 99.5%` sustained `> 60s` |
| **P99 Latency Post-Cutover** | `<= 200 ms` | `<= 270 ms` (`< 300 ms` NPCI) | `> 300 ms` sustained `> 90s` |
| **In-Flight Reconciliation Accuracy** | `100%` (`₹0` variance) | `100%` within T+0 recon (`15m`) | Any un-reconciled duplicate debit |
| **Data Sovereignty Compliance** | `0` bytes outside India | `0` CHD/Tx bytes outside India | Any non-India CHD/Tx packet |
| **Runbook Command Accuracy** | `100%` copy-paste executable | `>= 95%` (minor param update only) | Any blocking syntax/endpoint error |

---

## 2. Component-Level Drill Acceptance Criteria

* **Aurora Global DB (`Month 1`):** Multi-AZ failover `< 60s`; cross-region detach+promote `< 60s`; RDS Proxy reconnects `100%` of pods without restart.
* **ElastiCache + MSK (`Month 2`, `Month 8`):** ElastiCache promotes `< 40s`; MSK Replicator preserves consumer offsets with `0` duplicate webhook deliveries (`idempotent consumer` verified).
* **Route 53 DNS (`Month 4`):** `hc-paysecure-mumbai-composite` flips `UNHEALTHY` within `30s`; global resolvers converge within `45s` (`TTL = 30s`).
* **EKS Node Failure (`Month 5`):** `33%` node loss causes `< 0.1%` transient error rate; HPA/Karpenter replaces capacity within `90s`.
* **KMS & TLS (`Month 7`):** Dual-key rotation completes with `0` failed card tokenisations (`tokenisation-service`).
* **S3 RTC (`Month 10`):** `>= 99.9%` of 1,000 test settlement objects replicate to `ap-south-2` within `15 minutes` (target `99.99%`); delete markers rejected by WORM Object Lock.
* **Chaos Cascading Failure (`Month 11`):** Injecting 200ms Aurora latency or `fraud-detection` 5xx triggers Istio circuit breaker within `10s`; `payment-api` stays `>= 99.5%`.
