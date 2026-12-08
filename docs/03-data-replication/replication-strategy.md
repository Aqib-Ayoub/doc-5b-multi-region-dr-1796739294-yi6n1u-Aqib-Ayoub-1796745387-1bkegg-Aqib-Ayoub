# Multi-Region Data Replication Strategy (`ap-south-1` ↔ `ap-south-2`)

> **Deliverable 3:** Component-by-Component Replication Architecture, CAP Theorem Analysis, Latency Budget Calculations, and Split-Brain Resolution | **Target RPO:** `< 1 minute` (Design Target `< 5s` for OLTP) | **Baseline P99:** `180 ms` vs **NPCI UPI Ceiling:** `< 300 ms`

---

## 1. Latency Budget Exercise & Synchronous vs. Asynchronous Decision Framework

### 1.1 End-to-End Latency Budget Math
PaySecure's current single-region P99 transaction latency is **180 ms**, and NPCI UPI Technical Standards enforce an absolute ceiling of **300 ms end-to-end**:
$$\text{Remaining Cross-Region Latency Budget} = 300\text{ ms} - 180\text{ ms} = \mathbf{120\text{ ms}}$$

Network round-trip time (RTT) between **`ap-south-1` (Mumbai)** and **`ap-south-2` (Hyderabad)** is **15–25 ms** (median **20 ms**, P99 **28 ms**), whereas Mumbai to **`ap-southeast-1` (Singapore)** is **50–80 ms**. Crucially, synchronous cross-region replication does **not** add just a single RTT—a typical payment transaction performs **4–6 sequential stateful operations** (idempotency check → rate-limit lookup → tokenisation/Aurora read → Aurora ledger write → Kafka event publish).

$$\text{Naive Sync Overhead} = N_{\text{writes}} \times (\text{RTT}_{\text{Mumbai}\leftrightarrow\text{Hyd}} + t_{\text{remote\_fsync}})$$

* If `Aurora Write + DynamoDB Write + Kafka Produce` all executed synchronously cross-region (`3 × (25 ms + 12 ms)` = **+111 ms**), P99 latency would reach **`291 ms`** under calm conditions and **`340–410 ms` during evening settlement 3x write IOPS**—violating NPCI's 300 ms ceiling and triggering UPI timeouts!
* **Architectural Rule:** **Zero synchronous cross-region writes** on the critical payment path during normal operations. Instead, intra-region storage writes are synchronous across 3 AZs (`RPO = 0` inside Mumbai), while cross-region replication to Hyderabad is **asynchronous (`< 1s` lag)** for Aurora, DynamoDB, Redis, and MSK—preserving **`180 ms` P99 latency (`+0 ms` penalty)** while keeping real-world RPO at **`< 5 seconds`** (`12x` better than the 1-minute mandate).

---

## 2. CAP Theorem & PACELC Implications for Payment Systems

Under **Brewer's CAP Theorem** and Abadi's **PACELC** extension:
* **During a Network Partition (`P`):** A multi-region system cannot simultaneously guarantee linearizable **Consistency (`C`)** across both regions and **Availability (`A`)** for writes in *both* regions.
  * **PaySecure's Choice (CP on Ledger / Fenced AP on Idempotency):** For the core financial ledger (**Aurora PostgreSQL**), PaySecure chooses **CP (Single-Writer Consistency)** in Hot-Standby Active-Passive mode: only one region accepts writes at a time, enforced by Route 53 + AWS Step Functions fencing. For checkout session/idempotency tracking (**DynamoDB Global Tables**), PaySecure uses **AP/Eventual with Conditional Versioning + Rail Reconciliation (`ReqChkTxn`)**, preventing double-spends even under transient partitions.
* **During Normal Operation (`E` — Else):** Under **PACELC**, PaySecure chooses **`EL` (Low Latency = `180 ms`)** across regions rather than synchronous cross-region `EC` (which would blow the `300 ms` NPCI budget). Within a single region (`ap-south-1`), Aurora's 4-of-6 multi-AZ quorum provides local `PC/EC` (`< 2 ms` intra-region RTT).

---

## 3. Component-by-Component Replication Strategies

### 3.1 Amazon Aurora PostgreSQL (v15.4) — Aurora Global Database
* **Replication Mechanism:** **Aurora Global Database** using dedicated storage-layer physical log shipping from `ap-south-1` (Primary Writer `db.r6g.2xlarge` + 2 Readers) to `ap-south-2` (1 Standby `db.r6g.2xlarge` instance).
* **Synchronous vs. Asynchronous:** **Asynchronous** across regions (`< 1 second` typical lag). *(Note: Per [ERR-01](../deliberate-errors-found.md), Aurora Global DB does NOT offer `RPO=0` synchronous cross-region replication; Managed RPO `rds.global_db_rpo` has a hard minimum of `20s`, which we set to `rds.global_db_rpo = 30` only on non-burst or throttled paths—preferring dynamic application backpressure on `settlement-engine` so live OLTP `payment-api` is never stalled).*
* **Latency Impact:** **`+0 ms`** on Mumbai write path (`180 ms` P99 preserved).
* **Evening Batch Settlement Protection (3x Write IOPS):** `settlement-engine` batches updates in `2,000-row` chunks (`50 ms` pace) and pauses batch writes if `AuroraGlobalDBReplicationLag > 5,000 ms`, keeping RPO `< 5s` even during peak settlement windows.
* **Consistency & Conflict Model:** Single-writer strong ACID consistency in primary; eventual (`< 1s`) read consistency on secondary. Zero dual-writer conflicts.
* **Failure Modes & Mitigations:**
  * *Lag exceeds RPO (> 500 ms):* P1 CloudWatch alarm (`AuroraGlobalDBReplicationLag > 500 ms` for 2 checks) triggers settlement throttling.
  * *Logical bug corruption (`RB-02`):* Hourly PITR verification + `15-min` delayed logical clone stops corruption propagation.
* **Alert Thresholds:** `AuroraGlobalDBReplicationLag > 500 ms` for 2 consecutive 60s checks (`P1 - Critical`); `AuroraGlobalDBDataTransferBytes` drop to `0` (`P1 - Critical`).

### 3.2 Amazon DynamoDB — Global Tables (Multi-Active)
* **Replication Mechanism:** **DynamoDB Global Tables (v2019.11.21)** replicating `paysecure-idempotency-sessions` (`10,000 RCU / 5,000 WCU` with Auto-Scaling) bidirectionally between `ap-south-1` and `ap-south-2`.
* **Synchronous vs. Asynchronous:** **Asynchronous** cross-region replication (`< 1s` typical lag; strongly consistent reads in local home region, eventually consistent across regions).
* **Latency Impact:** **`+0 ms`** on local `PutItem` (`< 5 ms` intra-region). Adding cross-region synchronous commit does not exist natively in DynamoDB Global Tables and would add `20–35 ms` if emulated via application-level 2PC.
* **Conflict Resolution Strategy (LWW Mitigation):** DynamoDB Global Tables use **Last-Writer-Wins (LWW)** per item. To prevent an older stale write from overwriting a newer payment state during failovers or Active-Active retries:
  1. Partition keys encode region affinity where applicable (`MERCHANT#<id>#IDEM#<key>`).
  2. State history is written as **immutable append-only state items** (`STATE#<seq>#<region>`), while the master lock row uses monotonic `version` checks via conditional expressions (`attribute_not_exists(pk)`).
  3. Any cross-region LWW race detected on **DynamoDB Streams** invokes `reconciliation-worker` to verify truth against NPCI `ReqChkTxn`.
* **Alert Thresholds:** `ReplicationLatency > 1,000 ms` for 3 consecutive checks (`P1 - Critical`); `UserErrors / ThrottledRequests > 0` (`P2 - High`).

### 3.3 Amazon ElastiCache for Redis — Global Datastore
* **Replication Mechanism:** **ElastiCache Global Datastore** (`Cluster Mode Enabled`, 3 shards) with primary active cluster in `ap-south-1` and read-only passive replica cluster in `ap-south-2`.
* **Synchronous vs. Asynchronous:** **Asynchronous** replication (`< 2s` typical lag). Synchronous cross-region cache replication would defeat Redis's sub-millisecond SLA (`0.5 ms` → `25 ms`).
* **Latency Impact:** **`+0 ms`** on normal reads/writes.
* **Consistency & Failure Modes:** Eventual consistency (`< 2s`). In `ap-south-2`, secondary Redis cannot accept writes until promoted (`failover-global-replication-group`, `25–40s`). During failover, rate-limiting counters may lose `< 2s` of recent increments—acceptable fail-open tolerance; merchant configs are refreshed from Aurora/DynamoDB on cache miss.
* **Alert Thresholds:** `GlobalDatastoreReplicationLag > 2,000 ms` for 3 consecutive checks (`P2 - High`).

### 3.4 Amazon MSK (Apache Kafka) — Amazon MSK Replicator
* **Replication Mechanism:** **Amazon MSK Replicator** (managed serverless MirrorMaker 2 engine) continuously copying topics (`tx-events`, `settlement-triggers`, `webhook-deliveries`, `audit-logs`) and **consumer group offsets** from the 6-broker Mumbai cluster (`50,000 msg/s` peak) to the 3-broker (auto-scalable to 6) Hyderabad cluster.
* **Synchronous vs. Asynchronous:** **Asynchronous** (`2–10s` typical lag). Synchronous cross-region Kafka `acks=all` across 20 ms RTT would cap single-partition throughput and violate the 180 ms P99 budget.
* **Message Ordering & Deduplication:** Topics are partitioned by `merchant_id` so per-merchant ordering is preserved in replicated partitions. Consumers (`settlement-engine`, `webhook-dispatcher`, `audit-logger`) implement **idempotent consumer deduplication** using `(event_uuid, idempotency_key)` stored in Redis/Aurora so replayed messages around the `< 10s` offset sync boundary never trigger duplicate webhooks or double settlements.
* **Alert Thresholds:** `MSKReplicatorLagMessages > 10,000` for 5 minutes (`P2 - High`); `ReplicatorState != RUNNING` (`P1 - Critical`).

### 3.5 Amazon S3 — Cross-Region Replication with S3 RTC
* **Replication Mechanism:** **S3 Cross-Region Replication (CRR)** with **S3 Replication Time Control (S3 RTC)** enabled (`replication_time = 15 minutes`) and **S3 Versioning + Object Lock (WORM)** on both `ap-south-1` and `ap-south-2` buckets. *(Per [ERR-02](../deliberate-errors-found.md), standard CRR has no SLA; S3 RTC is mandatory for the 99.9% within 15-min financial SLA / 99.99% design target).*
* **Replication Scope:** Only non-real-time batch settlement files, encrypted audit logs (`audit-logger`), CloudTrail logs, and DB snapshot exports use S3 RTC; live OLTP transactions never depend on S3 replication speed.
* **Delete Marker Policy:** `delete_marker_replication` is **Disabled** (`Status: Disabled`) to protect DR archives against accidental or ransomware-driven deletions in Mumbai.
* **Alert Thresholds:** `OperationsPendingReplication > 5,000` or `ReplicationLatency > 900s` (`P2 - High`).

---

## 4. Summary Matrix & Failback Reconciliation

| Component | Replication Tool | Sync/Async | Typical Lag | Added Write Latency | Consistency Model | Primary Alert Threshold |
|---|---|---|---|---|---|---|
| **Aurora PostgreSQL** | Aurora Global DB (Storage) | Async (3-AZ sync local) | `< 1s` | `0 ms` | Strong (Primary) / Eventual (DR) | Lag `> 500 ms` × 2 (`P1`) |
| **DynamoDB** | Global Tables v2 | Async (Multi-Active) | `< 1s` | `0 ms` | Strong (Local) / Eventual (Peer) | Lag `> 1,000 ms` × 3 (`P1`) |
| **ElastiCache Redis** | Global Datastore | Async | `< 2s` | `0 ms` | Eventual | Lag `> 2,000 ms` × 3 (`P2`) |
| **Amazon MSK** | MSK Replicator | Async | `2–10s` | `0 ms` | Eventual (Partition-ordered) | Lag `> 10,000 msgs` / 5m (`P2`) |
| **Amazon S3** | CRR + **S3 RTC** | Async | `< 15m` (SLA) | `0 ms` | Eventual (Versioning + WORM) | Latency `> 900s` (`P2`) |

### Post-Failback Data Reconciliation
When `ap-south-1` recovers after a failover event, PaySecure **never** overwrites `ap-south-2` authoritative state with stale pre-crash `ap-south-1` data. Instead:
1. Any un-replicated `< 5s` tail transactions written in Mumbai just before crash are identified by querying NPCI `ReqChkTxn` & Acquiring Bank T+0 settlement files against Aurora `transactions` in `ap-south-2`.
2. `ap-south-1` Aurora is re-attached/rebuilt as a **secondary reader** syncing from `ap-south-2` until lag `= 0 ms`.
3. Only after checksum parity (`SUM(amount)` and `COUNT(*)` match across regions) is verified does a planned zero-downtime switchover restore primary authority to `ap-south-1`.
