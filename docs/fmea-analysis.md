# Failure Mode and Effects Analysis (FMEA) — PaySecure Multi-Region DR

> **Methodology (Section A6):** Every critical component in PaySecure Gateway's multi-region architecture is scored on a 1–10 scale for **Severity (S)**, **Occurrence (O)**, and **Detection (D)** (where higher `D` = harder to detect before impact). **Risk Priority Number (RPN) = S × O × D**. This register covers **24 failure modes** across compute, database, cache, messaging, DNS/network, security/KMS, CI/CD, observability, and external payment rails, directly driving DR investment prioritisation.

---

## 1. Scoring Scale Reference

| Score | Severity (S) | Occurrence (O) | Detection (D) |
|---|---|---|---|
| **1–2** | Negligible / isolated pod impact | Rare (< 1 per 5 years) | Automated real-time detection (< 10s) |
| **3–4** | Minor degradation (< 0.5% tx impact) | Unlikely (1 per 1–3 years) | Automated health check (10–60s) |
| **5–6** | Moderate outage (single service/AZ) | Occasional (1–2 per year) | Delayed alert / synthetic probe (1–5 min) |
| **7–8** | Major regional or data-loss event | Frequent (quarterly) | Manual log correlation / delayed (> 5 min) |
| **9–10** | Catastrophic (full outage / CHD breach / split-brain) | Very High (monthly without control) | Silent corruption / undetected until reconciliation |

---

## 2. Complete 24-Row FMEA Risk Register (Sorted by RPN Descending)

| ID | Component | Failure Mode | Effect on Payment System | S | O | D | **RPN** | Priority | Architectural Mitigation & Runbook Link |
|---|---|---|---|---|---|---|---|---|---|
| **FMEA-01** | **CI/CD Pipeline** | Single-region deployment (region drift) | `ap-south-2` runs stale microservice schema/API; failover fails silently | 8 | 4 | 5 | **160** | P1 | Dual-region GitOps gate (`ap-south-1` + `ap-south-2` parity check) + automated drift alert every 15m |
| **FMEA-02** | **Cross-Region Net** | Split-brain under active-active partition | Both regions accept writes independently; duplicate payouts / double-spend | 10 | 2 | 7 | **140** | P1 | Primary recommendation uses Hot-Standby Active-Passive single-writer Aurora + quorum fencing (`RB-05`) |
| **FMEA-03** | **DynamoDB Global** | Conflict resolution (LWW) overwrite on same key | Stale write overwrites newer idempotency status; potential duplicate charge | 8 | 3 | 6 | **144** | P1 | Composite partition key `merchant_id#region#idempotency_key` + conditional `attribute_not_exists` (`RB-05`) |
| **FMEA-04** | **Aurora Writer** | Software bug logical data corruption | 4,800+ corrupted tx rows replicate asynchronously to `ap-south-2` | 10 | 2 | 7 | **140** | P1 | Immutable audit ledger + hourly PITR validation + 15-min delayed logical clone + `RB-02` |
| **FMEA-05** | **Route 53 DNS** | Health check false negative (flapping/partial failure) | Failed Mumbai ALB still receives live merchant traffic; checkout timeouts | 9 | 2 | 7 | **126** | P1 | Multi-layer calculated health checks (`/health/deep` + CloudWatch composite) + synthetic canary (`RB-01`) |
| **FMEA-06** | **Observability** | Monitoring hosted solely in failed primary region | Blind during `ap-south-1` failure; automated failover triggers stall | 9 | 2 | 7 | **126** | P1 | Independent Prometheus/Alertmanager & CloudWatch synthetics running natively in `ap-south-2` |
| **FMEA-07** | **Microservices** | `fraud-detection` failure loop (cascading timeout) | Thread pool exhaustion in `transaction-processor`; success rate drops 99.8% → 42% | 8 | 4 | 4 | **128** | P1 | Istio circuit breakers + hard 40ms timeout + fail-open degraded-rule fallback (`RB-12`) |
| **FMEA-08** | **NetworkPolicy / TLS** | Expired TLS certificate or misconfigured CDE policy | 100% API/HTTPS TLS handshake failure across all 45,000 merchants | 9 | 3 | 4 | **108** | P1 | ACM auto-renewal + cert-manager + 30/14/7/1-day synthetic expiry alerts (`RB-09`) |
| **FMEA-09** | **Aurora Storage** | Underlying storage volume corruption | Data integrity compromised; checksum failures on ledger queries | 10 | 2 | 5 | **100** | P1 | Aurora 6-way 3-AZ quorum self-healing storage + PITR + weekly restore verification (`RB-02`) |
| **FMEA-10** | **Aurora Replication** | Cross-region lag exceeds RPO (> 60s) during batch | Evening settlement triples write IOPS; DR region breaches 1-min RPO | 8 | 4 | 3 | **96** | P1 | Batched throttled settlement writes (`5,000 rows/tx`) + P1 alert at `> 500ms` for 2 checks |
| **FMEA-11** | **EKS / CI/CD** | Ransomware encrypts worker nodes & runner | Malicious code injection or compute paralysis across cluster | 10 | 1 | 9 | **90** | P1 | Immutable Bottlerocket/EKS AMIs, read-only rootfs, GuardDuty EKS Runtime, air-gapped backups (`RB-11`) |
| **FMEA-12** | **DNS / Route 53** | DNS poisoning / BGP hijack / Route 53 API tamper | Merchant traffic redirected to rogue endpoint | 10 | 1 | 8 | **80** | P1 | DNSSEC enabled + Route 53 IAM SCP lock + MFA delete + external DNS probe every 60s (`RB-03`) |
| **FMEA-13** | **AWS KMS** | Multi-region CMK compromise | Attacker able to decrypt tokenised cardholder/PII data if exfiltrated | 10 | 1 | 8 | **80** | P1 | KMS usage anomaly alert (`> 3x` hourly baseline) + automated key revocation & envelope re-encryption (`RB-06`) |
| **FMEA-14** | **MSK Kafka** | Broker disk corruption or ZooKeeper/KRaft quorum loss | Event streaming halts; settlement triggers & webhooks queue behind | 8 | 3 | 3 | **72** | P2 | 6-broker 3-AZ spread + MSK Replicator to `ap-south-2` + DB transactional outbox fallback (`RB-04`) |
| **FMEA-15** | **ALB / API Gateway** | Volumetric DDoS attack (150,000+ req/s, 125x peak) | Legitimate 1,200 TPS merchant traffic starved by connection saturation | 8 | 3 | 3 | **72** | P1 | AWS Shield Advanced + WAF rate-based rules (2,000 req/5min/IP) + CloudFront edge absorption (`RB-07`) |
| **FMEA-16** | **Route 53 DNS** | Health check false positive (transient probe timeout) | Unnecessary failover triggered; brief connection drops & cache coldness | 7 | 3 | 3 | **63** | P2 | `failure_threshold = 3` across 15+ global checkers + multi-signal failover decision engine |
| **FMEA-17** | **ElastiCache Redis** | Primary node failure or global datastore promotion lag | Rate-limiter & merchant-config cache misses spike DB read load | 7 | 3 | 3 | **63** | P2 | Cluster mode multi-AZ replicas + fail-safe local in-pod LRU cache (60s TTL) + pre-warmed DR Redis |
| **FMEA-18** | **Aurora Connection Pool** | Connection pool exhaustion during Diwali 3–5x spike | `payment-api` / `transaction-processor` blocked waiting for PG connections | 8 | 4 | 2 | **64** | P1 | Amazon RDS Proxy in both regions (connection multiplexing + graceful queuing) + HPA tuning |
| **FMEA-19** | **Aurora Writer** | Single-AZ or writer instance crash | Transaction writes stall for 30–60s until Multi-AZ reader promoted | 9 | 3 | 2 | **54** | P1 | Aurora Multi-AZ reader replica (Tier-0 failover priority) + RDS Proxy sub-30s reconnect |
| **FMEA-20** | **NPCI / UPI Rail** | Nationwide third-party NPCI UPI outage | UPI success rate collapses while cards/netbanking remain healthy | 7 | 4 | 2 | **56** | P2 | PSP/rail-specific circuit breaker + automated merchant advisory to switch to Cards/Wallets (`RB-08`) |
| **FMEA-21** | **EKS Availability Zone** | Single AZ power loss (`ap-south-1a`) | Loss of 33% EKS nodes, 1 Aurora replica, 2 MSK brokers | 6 | 3 | 2 | **36** | P2 | 3-AZ spread + Karpenter/CAS auto-provisioning in `1b/1c` + `PodDisruptionBudget` (`RB-10`) |
| **FMEA-22** | **Secrets Manager** | Secret rotation desync across regions | Pods fail DB auth after automated 90-day credential rotation | 7 | 2 | 3 | **42** | P2 | Dual-user alternating rotation Lambda + Secrets Manager multi-region replication + SDK retry jitter |
| **FMEA-23** | **Client DNS Caching** | Long DNS TTL / JVM `InetAddress` caching ignores failover | Clients keep hitting dead Mumbai IP for 5+ min after Route 53 flips | 7 | 3 | 3 | **63** | P2 | Route 53 TTL = `30s` + merchant SDK `networkaddress.cache.ttl=15` advisory + BGP Anycast option |
| **FMEA-24** | **S3 Replication** | Unmonitored CRR backlog on audit/settlement buckets | Audit logs/reconciliation files delayed beyond 15-min RPO window | 5 | 2 | 4 | **40** | P3 | S3 Replication Time Control (S3 RTC) enabled + CloudWatch `OperationsPendingReplication` alarm |

---

## 3. Investment Prioritisation Based on RPN Tiers

1. **Tier 1 (RPN ≥ 120 — Immediate Architecture Mandates):**
   * Dual-region GitOps parity gates (**160**), Hot-Standby single-writer Aurora + DynamoDB composite keys (**140–144**), immutable audit + delayed PITR validation (**140**), Istio circuit breakers (**128**), multi-layer calculated Route 53 health checks & `ap-south-2`-resident monitoring (**126**).
2. **Tier 2 (RPN 70–119 — Hardening & Compliance Controls):**
   * Automated TLS lifecycle (**108**), Aurora 6-way storage + throttled evening settlement batching (**96–100**), EKS GuardDuty/immutable AMIs (**90**), DNSSEC + KMS anomaly containment (**80**), Shield Advanced + MSK Replicator (**72**).
3. **Tier 3 (RPN < 70 — Operational Resilience & Drill Automation):**
   * RDS Proxy connection pooling (**64**), client TTL governance & Redis fallback (**63**), NPCI rail isolation (**56**), AZ auto-scaling (**36**).
