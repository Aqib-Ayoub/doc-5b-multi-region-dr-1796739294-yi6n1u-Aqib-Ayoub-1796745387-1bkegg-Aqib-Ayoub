# Current-State Architecture Documentation (`ap-south-1` Mumbai)

![Current-State Architecture](architecture-diagram.png)

> **Source Diagram:** [architecture-diagram.drawio](architecture-diagram.drawio) | **Scope:** Single-Region Production Baseline for PaySecure Gateway Private Limited (`ap-south-1` Mumbai)

---

## 1. Executive Baseline & Operational Profile

PaySecure Gateway Private Limited operates a mid-tier payment aggregation platform in India supporting UPI, Credit/Debit Cards, Net Banking, Wallets, and Buy-Now-Pay-Later (BNPL) rails across **45,000 active merchants**. All production infrastructure currently resides exclusively within a single AWS region—**`ap-south-1` (Mumbai)**—inside a dedicated VPC (`10.10.0.0/16`) spanning three Availability Zones (`ap-south-1a`, `ap-south-1b`, `ap-south-1c`).

| Parameter | Current Baseline Value | Operational Implication |
|---|---|---|
| **Daily Transaction Volume** | ~3.2 million transactions/day | ~37.04 TPS (24h avg) / **55.56 TPS** (16h business-hour avg; see [ERR-03](../deliberate-errors-found.md)) |
| **Daily Transaction Value (GMV)** | ~500 crore INR (~$60M USD) | **₹20.83 crore/hour** (`₹34.72 lakh/min`) blocked during full outage |
| **Blended Revenue Rate (~1.8% MDR)** | ~9 crore INR/day | **₹37.50 lakh/hour** (`₹62,500/min`) direct gateway revenue loss |
| **Peak Throughput** | ~1,200 TPS (festival spikes) | Requires 21.6x headroom above business-hour average |
| **End-to-End P99 Latency** | 180 ms | 120 ms remaining below NPCI's 300 ms UPI transaction ceiling |
| **Trailing 12-Month Uptime** | **99.92%** (~7.0 hours downtime) | Fails RBI/NPCI resilience mandate (**99.99%**, ≤ 52.6 min/year) |
| **Annual Infrastructure Spend** | ~8.00 crore INR (~$960,000/yr) | Baseline (`1.0x`) for multi-region DR TCO modeling |
| **Engineering Workforce** | 42 total (**8 platform/infra**) | Tight operational bandwidth for complex DR tooling |
| **Compliance Posture** | PCI DSS Level 1, ISO 27001, SOC 2 Type II | Requires strict Cardholder Data Environment (CDE) isolation & India data residency |

---

## 2. Layer-by-Layer Architecture Breakdown

### 2.1 Edge Ingress & VPC Network Topology (`10.10.0.0/16`)
External merchant API calls and checkout traffic resolve via a single-region Amazon Route 53 DNS `A` record (`api.paysecure.in`) pointing directly to an Internet-facing **Application Load Balancer (ALB)** in `ap-south-1`.
* **Perimeter Security:** AWS WAF enforces OWASP Core Rule Set, geo-filtering, and basic IP rate limits at the ALB listener (`HTTPS :443`, TLS 1.3 enforced, HTTP `:80` disabled). However, AWS Shield Advanced is not yet enabled across multi-region edge anchors, leaving volumetric L3/L4/L7 bursts above ALB capacity exposed.
* **Subnet Tiering (3 AZs):**
  * **Public Subnets (`10.10.1.0/24`, `10.10.2.0/24`, `10.10.3.0/24`):** Host the public ALB and 3 NAT Gateways (one per AZ).
  * **Private Application Subnets (`10.10.11.0/24`–`10.10.13.0/24`):** Host 24 EKS worker nodes running the 11 non-CDE payment microservices.
  * **Private Database Subnets (`10.10.21.0/24`–`10.10.23.0/24`):** Host Amazon Aurora PostgreSQL, ElastiCache Redis, and Amazon MSK Kafka brokers with zero internet routing.
  * **Isolated PCI DSS CDE Subnets (`10.10.31.0/24`–`10.10.33.0/24`):** Dedicated network segment hosting `tokenisation-service` worker nodes and CDE-isolated database endpoints, governed by explicit Security Groups and Kubernetes `NetworkPolicy` objects (`paysecure-cde` namespace).
* **Private Connectivity:** **AWS Transit Gateway (TGW)** bridges the production VPC to corporate offices and site-to-site IPsec VPN tunnels connecting acquiring banks, card networks, and the NPCI UPI switch. **AWS PrivateLink** Interface/Gateway Endpoints route traffic privately to S3, KMS, and Secrets Manager without traversing the public internet.

### 2.2 Compute Tier & 12 Microservices (Amazon EKS)
PaySecure runs **Amazon EKS** across 24 worker nodes (`m6i.xlarge` / `c6i.xlarge` fleet) distributed evenly across `ap-south-1a/b/c`, hosting approximately **180 pods** across **12 microservices**. Inter-service RPCs use an **Istio service mesh** enforcing strict **mTLS** (`PEER_AUTHENTICATION: STRICT`), while Horizontal Pod Autoscalers (HPA) target 60% CPU utilization and custom TPS-per-pod metrics.

| # | Microservice | Namespace | Protocol / Port | Primary Responsibility & Data Stores |
|---|---|---|---|---|
| 1 | `payment-api` | `paysecure` | HTTPS `:8080` / gRPC | Merchant REST ingress, request validation, TLS termination handover, routes card PANs to `tokenisation-service` |
| 2 | `transaction-processor` | `paysecure` | gRPC `:9090` | Core finite-state machine (FSM), DynamoDB idempotency locking, bank/NPCI rail orchestration, Aurora ledger commit |
| 3 | `tokenisation-service` | `paysecure-cde` | mTLS `:8443` | **PCI DSS CDE isolated.** Tokenises/detokenises PANs using KMS envelope keys; transient CVV in RAM only; writes vault rows to CDE schema |
| 4 | `fraud-detection` | `paysecure` | gRPC `:9091` | Real-time ML risk scoring & velocity rules reading Redis counters and Aurora history |
| 5 | `rate-limiter` | `paysecure` | gRPC `:9092` | Distributed token-bucket throttling backed by ElastiCache Redis |
| 6 | `settlement-engine` | `paysecure` | Kafka / PG `:5432` | Consumes settled tx events from MSK; generates evening T+0/T+1 merchant payout batches in Aurora & S3 |
| 7 | `reconciliation-worker` | `paysecure` | Batch / PG `:5432` | Matches internal Aurora ledger against NPCI/acquiring bank clearing files in S3 |
| 8 | `webhook-dispatcher` | `paysecure` | Kafka / HTTPS out | Delivers signed async payment callbacks to merchant endpoints with exponential backoff |
| 9 | `notification-service` | `paysecure` | Kafka / SMS-Email | Sends customer OTP/receipt notifications and merchant operational alerts |
| 10 | `merchant-portal` | `paysecure` | HTTPS `:8443` | Self-service UI/API for 45,000 merchants (read-replica queries on Aurora) |
| 11 | `audit-logger` | `paysecure` | Kafka / S3 | Consumes immutable compliance audit stream (`tx-audit`) and archives WORM records to S3 |
| 12 | `health-monitor` | `paysecure` | HTTP `:8081` | Deep dependency probes (`/health/deep`) checking Aurora, DynamoDB, Redis, and MSK broker reachability |

### 2.3 Stateful Data, Caching, and Event Streaming Layer
* **Amazon Aurora PostgreSQL (v15.4, Multi-AZ):** Single primary writer (`db.r6g.2xlarge` in `ap-south-1a`, 8 vCPU, 64 GiB RAM) and two reader replicas (`ap-south-1b`, `ap-south-1c`). Stores `transactions`, `merchant_configs`, `tokenised_cards` (CDE schema), and `settlement_batches`. Storage replicates synchronously across 6 storage nodes in 3 AZs within Mumbai, providing `RPO = 0` for single-AZ failures, but **zero cross-region replication**.
* **Amazon DynamoDB (Single-Region):** Provisioned at **10,000 RCU / 5,000 WCU**, storing checkout `session_state` and `idempotency_keys` (`TTL = 24h`). Not yet configured as a multi-region Global Table.
* **Amazon ElastiCache for Redis (Cluster Mode Enabled):** Multi-AZ shards across 3 AZs caching merchant configurations, rate-limiting counters, and hot transaction status lookups. No Global Datastore standby exists.
* **Amazon MSK (Apache Kafka):** 6-broker cluster (`kafka.m5.xlarge` × 6, 2 brokers/AZ) with **7-day retention**, handling **~50,000 messages/second** at peak across `tx-events`, `settlement-triggers`, `webhook-deliveries`, and `audit-logs`.
* **Amazon S3:** Stores settlement CSV/ISO files, encrypted audit archives, and database backup exports inside `ap-south-1` only.

### 2.4 Security & Observability Infrastructure
* **Security:** Region-local AWS KMS CMKs (AES-256), AWS Secrets Manager (90-day automatic credential rotation), AWS CloudTrail, and Amazon GuardDuty.
* **Observability:** In-cluster **Prometheus + Grafana** (2,400 metrics, 350 active alerts), **ELK Stack** for log aggregation, **Jaeger** for distributed tracing, and **CloudWatch Alarms → PagerDuty**. Because the entire monitoring stack runs inside `ap-south-1`, a regional outage blinds alerting and incident triage simultaneously.

---

## 3. End-to-End Transaction Data Flow (Current Single-Region)

1. **Ingress (`0–15 ms`):** Merchant invokes `POST https://api.paysecure.in/v1/payments` over TLS 1.3 → Route 53 resolves to `ap-south-1` ALB → AWS WAF inspects payload → ALB forwards to `payment-api`.
2. **Rate Limit & Tokenisation (`15–35 ms`):** `payment-api` checks `rate-limiter` (Redis `:6379`). For card transactions, raw PAN/CVV is routed exclusively via Istio mTLS `:8443` to `tokenisation-service` in `paysecure-cde`, returning a format-preserving `token_id`.
3. **Idempotency & Fraud Check (`35–65 ms`):** `transaction-processor` executes conditional `PutItem` on DynamoDB (`idempotency_key`) and calls `fraud-detection` over gRPC (`< 25 ms` SLA).
4. **Rail Dispatch & Ledger Commit (`65–160 ms`):** `transaction-processor` dispatches `ReqPay` (UPI) or ISO-8583 auth (Cards) over Transit Gateway VPN to NPCI/Acquirer, commits final state (`CAPTURED`/`FAILED`) to Aurora Writer (`:5432`), and produces an event to MSK Kafka (`:9094`).
5. **Async Downstream (`160–180 ms P99`):** Client receives `200 OK` within 180 ms P99. Concurrently, `webhook-dispatcher`, `notification-service`, `settlement-engine`, and `audit-logger` consume the Kafka topic asynchronously.

---

## 4. Failure Domains & Single Points of Failure (SPOFs)

While PaySecure's Multi-AZ design absorbs single-pod or single-AZ hardware failures, **five critical architectural SPOFs** explain the historical **7.0 hours/year downtime (99.92%)** and prevent compliance with RBI's 2024 DR mandate:

1. **Regional Blast Radius (`ap-south-1` SPOF):** An AWS control-plane fault, regional networking failure, or cascading regional power/DNS incident renders 100% of compute, databases, queues, and bank VPNs unreachable.
2. **Absence of Cross-Region Stateful Replication:** Aurora backups, DynamoDB tables, Redis caches, MSK topics, and S3 settlement artifacts exist solely in `ap-south-1`. Recovery from a regional loss without cross-region replication would take **6–24+ hours** via cold snapshot restore—violating the **5-minute RTO** and **1-minute RPO** mandates by orders of magnitude.
3. **In-Region Observability Chicken-and-Egg Failure:** Hosting Prometheus, Grafana, ELK, and PagerDuty triggers inside `ap-south-1` means monitoring goes dark at the exact moment a regional outage occurs.
4. **Direct Aurora Connection Bottleneck:** `transaction-processor` and `settlement-engine` connect directly to Aurora without Amazon RDS Proxy, creating connection-pool exhaustion risk during failovers or Diwali 3–5x bursts.
5. **Single-Region Bank VPN & DNS Anchor:** Route 53 points to one ALB with no secondary health-checked target, and Transit Gateway bank VPNs terminate solely in Mumbai, blocking automated cutover even if compute were restarted elsewhere.
