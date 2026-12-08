# Multi-Region Active-Passive Architecture Design (Hot-Standby)

![Active-Passive Hot-Standby Architecture](active-passive-diagram.png)

> **Source Diagram:** [active-passive-diagram.drawio](active-passive-diagram.drawio) | **Status:** **PRIMARY RECOMMENDED ARCHITECTURE FOR Q3 2026** | **Target RTO:** `3m 15s` (< 5m mandate) | **Target RPO:** `< 5s` (< 1m mandate) | **Target Uptime:** `99.99%`

---

## 1. Region Selection Rationale & Latency Measurements

### 1.1 Primary & Secondary Region Pairing (`ap-south-1` ↔ `ap-south-2`)
PaySecure retains **`ap-south-1` (Mumbai)** as the active primary production region and designates **`ap-south-2` (Hyderabad)** as the Hot-Standby Disaster Recovery region:

| Region Pair | Measured RTT Latency | RBI Data Localisation Compliant? | AWS Service Parity (Aurora Global, DDB Global, ElastiCache Global, MSK Replicator, EKS) | Verdict |
|---|---|---|---|---|
| **`ap-south-1` (Mumbai) ↔ `ap-south-2` (Hyderabad)** | **15–25 ms** (median **20 ms**) | **Yes — 100% India Sovereign** | **Full parity** across all 5 stateful services, KMS MRK, Shield, WAF, Route 53 | **Primary + DR Pair** |
| `ap-south-1` (Mumbai) ↔ `ap-southeast-1` (Singapore) | 50–80 ms | **No** for CHD/Indian payment data storage | Full parity, but triggers cross-border RBI FAQ 24h deletion risk & PCI CDE boundary expansion | **Tertiary Non-CHD Telemetry/Status Fallback Only** |

* **Geographical & Seismic Independence:** Mumbai (Konkan coastal seismic Zone III, monsoon flood risk) and Hyderabad (Deccan plateau seismic Zone II, ~620 km inland) sit on separate power grids, distinct telecom fiber corridors, and independent weather/flood basins—eliminating correlated physical failure while preserving the lowest possible domestic AWS RTT (**15–25 ms**).
* **NPCI UPI Latency Budget Analysis:** Even after an unscheduled failover shifts 100% of live traffic to Hyderabad, merchant-to-Hyderabad TLS latency differs from Mumbai by **≤ +8–12 ms** for West/North merchants (and improves by `-10 ms` for South India merchants). Because Aurora, Redis, and MSK all become **local writers** in `ap-south-2` post-promotion, end-to-end P99 latency remains **~185–192 ms**, comfortably inside the **300 ms NPCI UPI ceiling** (`> 108 ms` safety margin).

### 1.2 Tertiary Failover Option (`ap-southeast-1` Singapore)
If both Indian AWS regions (`ap-south-1` and `ap-south-2`) suffer a simultaneous catastrophic outage (e.g., nationwide AWS India control-plane partition):
* **Permitted Scope:** Only **static merchant status pages (`status.paysecure.in` via S3/CloudFront)** and **anonymised/non-PII operational telemetry** (`Prometheus/PagerDuty` witness) may fail over to `ap-southeast-1`.
* **Strict Regulatory Boundary:** Cardholder Data (CHD), Transaction Data, and Merchant Bank Account Data **never replicate to Singapore**, ensuring zero violation of RBI Data Localisation Circular (2018/2023) and PCI DSS v4.0 CDE rules. If both Indian regions are down simultaneously, PaySecure executes controlled merchant circuit-breaking (`HTTP 503 Retry-After`) and activates its out-of-band crisis communication protocol rather than risking illegal cross-border CHD storage.

---

## 2. Topology & Component-by-Component Standby Architecture

In steady-state operation, `ap-south-1` serves **100% of live payment traffic** (`55.56 TPS` business-hour avg, `1,200 TPS` festival peak), while `ap-south-2` operates a **Cost-Optimised Hot-Standby** (`1.39x` annual cost multiplier = `₹11.12 Cr/yr`, within the board's `1.4x` budget cap).

### 2.1 Compute & Ingress Layer (`ap-south-2`)
* **Edge Ingress:** Identical **AWS WAF** WebACL (managed via shared Terraform module) and **ALB** (`TLS 1.3`) provisioned and active in `ap-south-2`, protected under the same account-level **AWS Shield Advanced** subscription.
* **EKS Hot-Standby Fleet:** Runs **6 warm worker nodes** (`2 per AZ` across `ap-south-2a/b/c`) with minimum **6 warm pods per critical service** (`payment-api`, `transaction-processor`, `tokenisation-service`, `fraud-detection`, `rate-limiter`). This baseline warm footprint immediately serves **100% of steady-state business-hour traffic (`55.56 TPS` → up to `~400 TPS`) with zero cold-start delay**, while **Karpenter + pre-cached ECR container images** scale nodes from 6 → 24 (`1,200 TPS` peak) in **45–90 seconds**.
* **Connection Pooling:** **Amazon RDS Proxy** runs pre-warmed in `ap-south-2`, decoupling pod TCP pools from Aurora writer endpoint switches.
* **Bank & NPCI Connectivity:** Dedicated **Transit Gateway** and redundant **Site-to-Site IPsec VPN / Direct Connect** tunnels to NPCI and acquiring banks are pre-established in `ap-south-2` with BGP active/passive weights, enabling instant route convergence upon failover without waiting on bank firewall tickets.

### 2.2 Stateful Data & Replication Receivers
1. **Aurora PostgreSQL Global Database:**
   * `ap-south-1` hosts 1 Writer (`db.r6g.2xlarge`) + 2 Readers.
   * `ap-south-2` hosts **1 standby `db.r6g.2xlarge` cluster instance** continuously receiving **asynchronous storage-level log replication (`< 1s` typical lag)** across the AWS intra-India private backbone.
   * **Evening Batch Protection:** `settlement-engine` commits in bounded `2,000-row` micro-batches with lag-driven throttling (`pause if AuroraGlobalDBReplicationLag > 5s`) so 3x evening IOPS never breach the 1-minute RPO guarantee.
   * **Cost-Optimised Scale-Out:** During failover, `ap-south-2`'s standby instance promotes to Writer in `45–60s`, and the failover Step Function asynchronously attaches 1–2 additional read replicas (`T+4m`) for `merchant-portal` offloading.
2. **Amazon DynamoDB Global Tables (Multi-Active Engine):**
   * Replicated natively across `ap-south-1` and `ap-south-2` (`10,000 RCU / 5,000 WCU` auto-scaled).
   * Requires **0 seconds of promotion time**—idempotency keys and checkout sessions written in Mumbai are available in Hyderabad in `< 1s`, preventing duplicate charges when in-flight merchant transactions retry after failover.
3. **ElastiCache Redis Global Datastore:**
   * Primary cluster in `ap-south-1`; Read-Only secondary cluster in `ap-south-2` receiving async replication (`< 2s` lag).
   * Pre-warms merchant configurations and rate-limiting state in memory so promoted traffic does not trigger a cold-cache thundering herd on Aurora.
4. **Amazon MSK + MSK Replicator:**
   * 6-broker primary cluster in Mumbai; **3-broker standby cluster in Hyderabad** (expandable to 6 via Terraform/API) receiving continuous topic & consumer-group offset replication via **Amazon MSK Replicator** (`2–10s` typical lag).
5. **S3, KMS & Secrets Manager:**
   * **S3 Cross-Region Replication with S3 Replication Time Control (S3 RTC)** ensures 99.9% SLA / 99.99% target replication within 15 minutes to WORM Object Lock buckets in Hyderabad.
   * **AWS KMS Multi-Region Keys (`mrk-*`)** share identical key material across `ap-south-1` and `ap-south-2` so tokens/ciphertexts encrypted in Mumbai decrypt natively in Hyderabad without re-encryption.
   * **AWS Secrets Manager** automatically replicates 90-day rotating DB/API secrets to `ap-south-2`.

### 2.3 Independent DR Control & Observability Plane
To solve the observability chicken-and-egg problem, `ap-south-2` runs an **independent Prometheus + Alertmanager + CloudWatch Synthetics + AWS Step Functions Failover Orchestrator**. Every 60 seconds, external & Hyderabad-hosted synthetic probes execute end-to-end canary checks against `ap-south-1` (`/health/deep` + synthetic ₹1 test auth).

---

## 3. Failover Topology, Trigger Points & Promotion Sequence

### 3.1 Multi-Layer Failover Triggers
A failover is triggered **only** when a composite signal confirms a true regional outage (preventing false-positive failovers from single-probe blips):
1. **Route 53 Calculated Health Check** fails (`api.paysecure.in/health/deep` returns non-200 or times out across `>= 3` consecutive `10s` probes = **30s detection**).
2. **Independent `ap-south-2` Synthetic Probe** confirms Mumbai ALB/API unreachability from ≥ 2 availability checkers.
3. **Human or Automated Gate (`RB-01`):** For complete regional failure, AWS Step Functions initiates automated promotion at `T+30s` (or Incident Commander approves in `< 15s` via PagerDuty/Slack Action).

### 3.2 Parallel Promotion Sequence (`Total RTO = 195 seconds = 3m 15s`)

```text
T+0s   : Primary ap-south-1 regional outage occurs
T+30s  : Route 53 Calculated Health Check (10s x 3) + ap-south-2 Probe trigger P1 + Step Functions
T+30s  : [PARALLEL STEP 1] Aurora Global DB:
         - Planned/healthy control plane: `aws rds failover-global-cluster` (~45s)
         - Dead primary region: `aws rds remove-from-global-cluster` + `promote-read-cluster` (~50-60s)
T+30s  : [PARALLEL STEP 2] ElastiCache Global Datastore:
         - `aws elasticache failover-global-replication-group` promotes ap-south-2 to Primary (~30s)
T+30s  : [PARALLEL STEP 3] EKS & Karpenter Warm-Up:
         - Verify 6 warm pods/svc ready; Karpenter scales nodes 6 -> 24 if burst > 350 TPS (~45-90s)
T+30s  : [PARALLEL STEP 4] MSK Replicator:
         - Pause Mumbai->Hyderabad replicator; switch producers to ap-south-2 bootstrap;
         - `settlement-engine` & `webhook-dispatcher` resume from replicated offsets (~25s)
T+90s  : [CUTOVER] Route 53 Failover Record flips 100% DNS to ap-south-2 ALB (30s TTL)
T+135s : 30s DNS TTL + global edge propagation complete; new merchant TLS connections hit Hyderabad
T+195s : Merchant SDK connection pools refreshed (2s TCP timeout + 15s JVM DNS TTL),
         retry storms absorbed via token bucket + DynamoDB idempotency -> FULL STEADY STATE
```

### 3.3 Standby Warm-Up & Aurora/ElastiCache Promotion Nuances
* **Aurora Detached Promotion vs Managed Failover:** When `ap-south-1` is completely unreachable (Scenario 1), `aws rds failover-global-cluster` (managed switchover) may hang waiting to synchronize final WAL buffers from the dead primary. Therefore, our Step Functions orchestrator uses a **15-second timeout** on managed failover before executing **unplanned detach-and-promote** (`remove-from-global-cluster` followed by `promote-read-cluster`), keeping DB promotion deterministic under **60 seconds**.
* **ElastiCache Promotion:** `failover-global-replication-group --global-replication-group-id paysecure-global-redis --primary-region ap-south-2 --primary-replication-group-id paysecure-redis-dr` promotes the Hyderabad cache cluster to writable primary in **25–40 seconds** while retaining all cached merchant configs in RAM.
* **Post-Failover Failback:** Once `ap-south-1` recovers, PaySecure does **not** immediately bounce traffic back during peak hours. Mumbai is rebuilt/re-attached as a **secondary reader** in the flipped Global DB (`ap-south-2` → `ap-south-1`), MSK Replicator reverses direction (`ap-south-2` → `ap-south-1`), and a **planned zero-downtime switchover** returns primary authority to Mumbai during the next Sunday 03:00 IST maintenance window (`docs/09-advanced-sandbox/zero-downtime-region-migration.md`).

---

## 4. Network & Security Architecture Across Regions

* **Cross-Region VPC Peering / Transit Gateway Inter-Region Peering:** Connects `10.10.0.0/16` (Mumbai) and `10.20.0.0/16` (Hyderabad) with non-overlapping CIDRs over encrypted AWS private backbone links (`TLS 1.3`).
* **IAM & WAF Parity:** Terraform enforces identical WAF rules, Security Groups, KMS key policies (`aws:RequestedRegion in ["ap-south-1", "ap-south-2"]`), and Kubernetes `NetworkPolicy` manifests (`paysecure-cde` isolation) across both regions, checked every 15 minutes by automated drift detection (`FMEA-01`).
* **DNSSEC & Route 53 Protection:** DNSSEC signing is enabled on `paysecure.in`, and Route 53 record modifications require MFA-authenticated IAM roles + CloudTrail alerting (`RB-03`).

### 4.1 Subnet-to-Subnet Parity & PCI DSS CDE Isolation in `ap-south-2`
To eliminate configuration drift between regions (`FMEA-01`, RPN 160), both VPCs share an identical four-tier subnet topology shifted cleanly on the second octet (`10.10.x.0/24` in Mumbai vs. `10.20.x.0/24` in Hyderabad):

| Subnet Tier | Mumbai (`ap-south-1a/b/c`) | Hyderabad (`ap-south-2a/b/c`) | Hosted Workloads & Controls |
|---|---|---|---|
| **Public Edge** | `10.10.1–3.0/24` | `10.20.1–3.0/24` | Internet-facing ALB (`TLS 1.3`), AWS WAFv2, Shield Advanced, 3 NAT Gateways (1/AZ) |
| **Private App** | `10.10.11–13.0/24` | `10.20.11–13.0/24` | EKS worker nodes (`paysecure` namespace, 11 non-CDE microservices, Istio sidecars) |
| **Private Data** | `10.10.21–23.0/24` | `10.20.21–23.0/24` | Aurora PostgreSQL, RDS Proxy, ElastiCache Redis, Amazon MSK brokers (zero IGW route) |
| **Isolated CDE** | `10.10.31–33.0/24` | `10.20.31–33.0/24` | Dedicated `tokenisation-service` nodes (`paysecure-cde` namespace), CDE Aurora proxy |

* **Cross-Namespace CDE Segmentation:** Kubernetes `NetworkPolicy` manifests (`configs/kubernetes/network-policies/cde-isolation.yaml`) enforce PCI DSS Requirement 1.3 in both regions simultaneously. Specifically, `tokenisation-isolation` restricts ingress on port `:8443` exclusively to `payment-api` pods inside the `paysecure` namespace (explicitly matching both `namespaceSelector` and `podSelector` — fixing the missing `namespaceSelector` bug from Appendix B.4) and restricts egress strictly to `aurora-proxy:5432` and VPC-local PrivateLink KMS endpoints.
* **Connection Pool Resilience via Amazon RDS Proxy:** A classic failure mode during hot-standby failover is **connection storm exhaustion**: when 180 pods across 12 microservices simultaneously lose TCP sockets to the primary database and reconnect to the newly promoted writer, PostgreSQL's `max_connections` limit (`~2,000` on `db.r6g.2xlarge`) can saturate before worker authentication completes. PaySecure deploys **Amazon RDS Proxy** in both `ap-south-1` and `ap-south-2`, maintaining pre-warmed backend database connections, pinning session state only when required, and gracefully queuing sub-second bursts during promotion (`< 30s` reconnect recovery).
* **Secrets & Certificate Synchronisation:** AWS Secrets Manager automatically replicates database master/application credentials (`paysecure/production/aurora-creds`) and partner bank API keys from `ap-south-1` to `ap-south-2` encrypted under the India-locked KMS Multi-Region Key (`mrk-*`). Alternating 90-day rotation ensures zero credential mismatch if failover occurs during a rotation window.

### 4.2 Operational Sustainability for an 8-Person Platform Team
With **8 platform/infrastructure engineers** out of 42 total engineers (`~320` engineering hours/week), maintaining two active clusters manually would induce severe toil and alert fatigue. The Hot-Standby Active-Passive design keeps steady-state DR maintenance under **20 hours/week (`~6.25%` team capacity)** through three automation pillars:
1. **Single Parameterized Terraform & ArgoCD GitOps Pipeline:** Any change to WAF rules, EKS addons, Kubernetes `NetworkPolicy` objects, or Prometheus alerts deploys identically to `ap-south-1` and `ap-south-2` through a mandatory dual-region CI/CD gate (`FMEA-01`). Pull requests fail automatically if a staging drift check detects divergence between Mumbai and Hyderabad manifests.
2. **Automated Weekly Verification (`52 checks/year`):** Instead of manual engineer checklists, `scripts/health-checks/dr_readiness_check.py` and an automated weekly Aurora PITR fast-clone restore job verify lag thresholds, certificate expiries, and backup recoverability every Sunday at 02:00 IST, filing signed compliance evidence directly into `S3 Object Lock`.
3. **Clear Headcount Scaling Triggers:** The 8-engineer platform team remains healthy up to **~5M–6M daily transactions**. Beyond that inflection point (projected 2027), PaySecure will hire **+3 SREs** (1 DBRE, 1 Mesh/K8s SRE, 1 FinOps/Automation SRE) prior to sharding into Phase-2 Active-Active.

---

## 5. Summary Assessment & Recommendation

The **Cost-Optimised Hot-Standby Active-Passive (`1.39x` cost, `₹11.12 Cr/yr`)** design satisfies **every** regulatory, technical, budgetary, and staffing constraint facing PaySecure in Q3 2026:
* **Uptime:** Improves from `99.92%` (`7 hrs/yr`) to **`99.99%` (`< 25 min/yr` projected)**, exceeding the `52.6 min/yr` ceiling.
* **RTO / RPO:** **3m 15s RTO** (`< 5m` NPCI/RBI mandate) and **< 5s RPO** (`< 1m` mandate).
* **Zero Split-Brain Risk:** Single-writer Aurora PostgreSQL completely eliminates dual-writer ledger corruption and settlement divergence.
* **Team & Budget Fit:** Easily operated by PaySecure's **8 platform engineers** and fits inside the **1.40x board budget cap**.
