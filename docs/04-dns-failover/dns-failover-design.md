# DNS Failover & Health Check Specification (Amazon Route 53)

> **Deliverable 4:** Multi-Layer Route 53 Health Checks, TTL Strategy, Connection Pool & Retry-Storm Mitigation, and Real-World RTO Proof | **Artifacts:** [health-check-config.yaml](health-check-config.yaml), [route53-config.json](route53-config.json), [failover-timing-diagram.md](failover-timing-diagram.md)

---

## 1. Failover Architecture & Multi-Layer Health Check Design

Amazon Route 53 serves as PaySecure's authoritative DNS failover control plane for `api.paysecure.in`, `checkout.paysecure.in`, and `webhooks.paysecure.in`. Relying on a naive single TCP/HTTP ping invites two fatal failure modes identified in our FMEA (`FMEA-05` RPN 126, `FMEA-16` RPN 63):
* **False Negatives:** The ALB returns `200 OK` on a static `/ping` route even when Aurora, DynamoDB, or Kafka inside `ap-south-1` has deadlocked.
* **False Positives:** A transient ISP blip triggers an unnecessary cross-region failover.

### 1.1 Three-Tier Calculated Health Check Architecture
To eliminate both false negatives and false positives, PaySecure deploys a **Route 53 `CALCULATED` Health Check (`hc-paysecure-mumbai-composite`)** that requires **`HealthThreshold = 2` of `3`** child checks to stay healthy:

| Child Health Check ID | Type | Target / Metric | Interval & Threshold | Failure Meaning |
|---|---|---|---|---|
| **HC-1 (`hc-mumbai-deep-api`)** | `HTTPS` (`:443`) | `alb-ap-south-1.paysecure.in/health/deep` (verified TLS + string match `"status":"UP"`) | `10s` interval, `3` consecutive failures (**30s detect**) | ALB, WAF, EKS `payment-api`, or deep Aurora/DynamoDB/Redis reachability failed |
| **HC-2 (`hc-mumbai-synthetic-tx`)** | `CLOUDWATCH_METRIC` | `PaySecure/DR` `SyntheticTxSuccess` alarm (run every 60s from `ap-south-2`) | Evaluated every `60s` (`< 1` success for 1 period) | End-to-end ₹1 test transaction failed to reach Aurora + MSK |
| **HC-3 (`hc-mumbai-api-slo`)** | `CLOUDWATCH_METRIC` | `PaymentAPISuccessRate < 99.5%` for `2 minutes` (`ap-south-1` ALB 5xx + app errors) | `60s` period × `2` datapoints | Grey failure / cascading microservice timeout (`RB-12`) |

* **Why `CALCULATED` (`min 2 of 3`) Works:** A single transient packet drop on one probe cannot trigger failover; conversely, if Mumbai suffers a genuine infrastructure or grey failure, `HC-1` (30s) + `HC-3` or `HC-2` flip the calculated check to `UNHEALTHY` deterministically within **30–60 seconds**.

---

## 2. DNS TTL Strategy & Real-World RTO Proof (`195 Seconds = 3m 15s`)

### 2.1 TTL Selection (`30 Seconds` for Hot-Standby; `10 Seconds` for Active-Active)
| Record | Routing Policy | TTL | Justification |
|---|---|---|---|
| `api.paysecure.in` | `FAILOVER` (`PRIMARY` `ap-south-1` / `SECONDARY` `ap-south-2`, `EvaluateTargetHealth = true`) | **30s** | Balances low normal DNS query overhead (~185 QPS across 45k merchants) with fast post-failover convergence (`<= 30s` compliant cache expiry). |
| `portal.paysecure.in` | `FAILOVER` (`PRIMARY` / `SECONDARY`) | **60s** | Merchant dashboard tolerates slightly higher propagation window (`~60s`) with better edge caching. |
| `status.paysecure.in` | `FAILOVER` (Primary `ap-south-2` → Tertiary `ap-southeast-1` S3/CloudFront) | **30s** | Guarantees merchant status advisory remains reachable even if both Indian regions fail (zero CHD involved). |

### 2.2 Defeating the "8–10 Minute Real-World RTO" Trap (BCRB Challenge 2)
Critics rightly observe that serializing `Detection (30s) + DB Failover (90s) + TTL (60s) + Pool Hangs` would push real-world RTO to 8–10 minutes. PaySecure keeps real-world RTO strictly at **3 min 15 sec (195 seconds)** through four engineered controls:
1. **30s TTL (Not 60s):** Cuts worst-case standard resolver cache expiration in half (`<= 30s`, with global Route 53 propagation complete in `~45s`).
2. **Parallel Orchestration (Not Serial):** At `T+30s`, AWS Step Functions in `ap-south-2` promotes Aurora (`45–60s`), ElastiCache (`30s`), MSK (`25s`), and EKS (`45s` warm scale) **concurrently** while Route 53 flips DNS (`< 5s` control plane API).
3. **Zero Stale Client Socket Hangs:** PaySecure's merchant SDKs enforce `connectTimeout = 2000ms`, `readTimeout = 5000ms`, `Keep-Alive maxAge = 30s`, and JVM `networkaddress.cache.ttl = 15s`. Dead Mumbai sockets abort in `2s` and re-resolve DNS immediately.
4. **Retry-Storm Shielding:** SDKs apply exponential backoff with full jitter (`500ms * 2^n + jitter`); `ap-south-2` keeps 6 warm nodes ready 24/7 (`55.56 TPS` avg absorbed immediately) and sheds non-payment portal queries (`503 Retry-After: 5`) for 60s while Karpenter scales to 24 nodes.

---

## 3. Security Controls on Route 53 & Failover Execution

* **DNSSEC Enabled:** Cryptographic RRSIG/DS validation (`ECC_NIST_P256` Key Signing Key in `us-east-1` KMS) on `paysecure.in` detects and blocks DNS cache poisoning (`RB-03`).
* **IAM SCP & MFA Protection:** `route53:ChangeResourceRecordSets` is restricted strictly to the automated `PaySecureDRFailoverRole` (triggered only by verified Step Functions / CloudWatch composite alarms) and break-glass Incident Commander IAM roles requiring hardware MFA.
* **CloudTrail Alerting:** Any out-of-band `ChangeResourceRecordSets` or `UpdateHealthCheck` API call fires an immediate `P1` PagerDuty security alert.

---

## 4. Client Resolver Behaviour, Recursive Caching & BGP Anycast Trade-Off

A realistic DNS failover specification must account for non-compliant recursive resolvers and merchant HTTP client behaviour across India's telecom ISPs:
1. **Merchant SDK & JVM DNS Cache Governance:** Default Java runtimes cache DNS resolutions (`networkaddress.cache.ttl`) **forever (`-1`)** when a SecurityManager is active, or for `30s` otherwise. PaySecure's official Java/Python/Node/Go SDKs explicitly configure `networkaddress.cache.ttl=15` and `HTTP Keep-Alive maxAge=30s` with `connectTimeout=2000ms` so dead Mumbai ALB sockets fail fast and force immediate re-resolution without waiting for stale TCP timeouts.
2. **Dual-Provider Secondary DNS Contingency (`RB-03`):** Because Route 53's control plane operates globally out of `us-east-1`, PaySecure maintains an automated **Cloudflare Secondary DNS** sync pipeline (`route53-config.json` → Terraform/API mirror) plus pre-provisioned **AWS Global Accelerator (BGP Anycast)** static IPs for Tier-1 merchants and NPCI/bank webhooks. If Route 53 itself ever experiences an API or authoritative edge disruption, traffic can switch onto Cloudflare DNS or direct BGP Anycast IPs (`< 30s` convergence, zero DNS TTL dependency).
3. **Health Check Pricing Accuracy (`SEC-03`):** Per [ERR-03/SEC-03](../deliberate-errors-found.md), PaySecure budgets **$2.50/month per HTTPS + 10s fast-interval AWS endpoint health check** (`$0.50` base + `$1.00` HTTPS string-match + `$1.00` 10s interval) rather than the naive `$0.50/mo` figure cited in Section E.7 of the brief, ensuring exact FinOps alignment in [cost-model.xlsx](../06-cost-analysis/cost-model.xlsx).
