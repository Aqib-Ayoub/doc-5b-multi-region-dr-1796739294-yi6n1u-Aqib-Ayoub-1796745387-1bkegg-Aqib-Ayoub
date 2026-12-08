# Multi-Region Active-Active Architecture Design

![Active-Active Multi-Region Architecture](active-active-diagram.png)

> **Source Diagram:** [active-active-diagram.drawio](active-active-diagram.drawio) | **Status:** **PHASE-2 TARGET ARCHITECTURE (2027–2028 AT 1,500 CR/DAY)** | **Target RTO:** `< 15s` | **Target RPO:** `< 1s–5s` | **Cost Multiplier:** `1.92x` (`₹15.36 Cr/yr`)

---

## 1. Architectural Overview & Traffic Distribution Topology

In an Active-Active multi-region deployment, both **`ap-south-1` (Mumbai)** and **`ap-south-2` (Hyderabad)** simultaneously process live production payment traffic. Incoming merchant requests (`55.56 TPS` business-hour average, `1,200 TPS` festival peak) are split **50/50** across both regions (`~28 TPS` avg / `600 TPS` peak per region during normal operations, with each region provisioned to burst to `1,200 TPS` if the peer fails).

### 1.1 DNS & Sticky Merchant Routing Topology
* **Primary Routing Layer (`Route 53 Latency-Based + Weighted + Health-Checked`):**
  * `api.paysecure.in` uses **Route 53 Latency-Based Routing (LBR)** with **10-second TTL** and DNSSEC enabled. Clients in Western/Northern India route to Mumbai (`ap-south-1`); clients in Southern/Eastern India route to Hyderabad (`ap-south-2`).
  * **Why Sticky Merchant Affinity Matters:** Pure random round-robin routing sends retries for the same transaction and concurrent queries for the same merchant to *both* regions, maximizing cross-region write conflicts. Instead, an edge routing layer (or deterministic subdomain/edge worker using `hash(merchant_id) % 2`) pins each of PaySecure's **45,000 merchants** to a **Home Region** (`22,500` merchants in Mumbai, `22,500` in Hyderabad) during healthy operation, automatically draining to the surviving region within `< 15s` if a regional health check fails.
* **Outlier Detection & Circuit Breaking:** Route 53 Calculated Health Checks (`10s` interval × `2` failures = `20s` fast fail, paired with AWS Global Accelerator / ALB target draining) remove a degraded region from DNS rotation without requiring manual database promotion.

---

## 2. Latency Budget & Database Topology Options

PaySecure's baseline P99 latency is **180 ms**, leaving **120 ms** of headroom below NPCI's **300 ms end-to-end UPI ceiling**. Because `ap-south-1` ↔ `ap-south-2` RTT is **15–25 ms** (median `20 ms`), Active-Active must manage the database write path carefully:

### Option A: Single-Writer Aurora Global DB + Write Forwarding (Monolithic Schema)
* **How it works:** Aurora Primary Writer remains in `ap-south-1`; `ap-south-2` enables **Aurora Global Write Forwarding** (`enable_global_write_forwarding = true`).
* **Latency Impact:** Every write originating in Hyderabad incurs `1 × RTT` (`20 ms`) to forward the SQL statement to Mumbai + `~10–15 ms` session-consistency wait (`aurora_replica_read_consistency = SESSION`) = **+30–35 ms added to Hyderabad P99** (`180 ms + 35 ms = 215 ms < 300 ms`).
* **Limitation:** Does **not** yield zero-RTO if Mumbai itself dies (Hyderabad still needs 45–60s to promote Aurora), and evening settlement bursts (3x write IOPS) amplify write-forwarding contention.

### Option B: Merchant-Sharded Cell Architecture (True Active-Active Writers — Recommended for Active-Active)
* **How it works:** Aurora is partitioned into **independent regional cells** by `merchant_id`:
  * **Cell A (Merchants `00001–22500`):** Authoritative Aurora Writer in `ap-south-1` (replicated asynchronously as read-standby to `ap-south-2`).
  * **Cell B (Merchants `22501–45000`):** Authoritative Aurora Writer in `ap-south-2` (replicated asynchronously as read-standby to `ap-south-1`).
* **Latency Impact:** **0 ms cross-region write penalty** during normal operation (`180 ms` P99 preserved in both regions!).
* **Failure Behaviour:** If Mumbai fails, Cell B merchants experience **0 ms downtime** (`RTO = 0s`), while Cell A merchants fail over to Hyderabad's promoted Cell A replica in `< 60s` (`50%` blast radius reduction!).

---

## 3. Data Consistency, Conflict Resolution & Idempotency Sharing

The hardest engineering problem in Active-Active payment systems is preventing **double-spending, duplicate charges, and ledger divergence** when both regions process requests simultaneously.

### 3.1 Idempotency Key Sharing via DynamoDB Global Tables
* **Mechanism:** **DynamoDB Global Tables** operate natively in **multi-active** mode across `ap-south-1` and `ap-south-2` (`< 1s` typical replication lag).
* **Composite Key & Conditional Write Discipline:**
  * Partition Key: `pk = MERCHANT#<merchant_id>#IDEM#<idempotency_key>`
  * Sort Key: `sk = TX_LOCK`
  * Before `transaction-processor` ever sends a debit request to NPCI or an Acquiring Bank, it executes a local **conditional `PutItem`**:
    ```text
    ConditionExpression: attribute_not_exists(pk) OR (#status = :init AND #region = :current_region)
    ```
* **Conflict Resolution Strategy (Mitigating DynamoDB Last-Writer-Wins / LWW):**
  * DynamoDB Global Tables resolve concurrent cross-region writes to the *same* item using **Last-Writer-Wins (LWW)** based on wall-clock timestamp. LWW is dangerous for mutable balances or status fields (e.g., an older `INITIATED` write with a skewed clock overwriting a newer `CAPTURED` write).
  * **PaySecure's Append-Only State Pattern:** Instead of mutating a single status attribute blindly, PaySecure writes **immutable state-transition items** (`sk = STATE#<seq_num>#<region>#<hlc_ts>`, e.g., `STATE#01#ap1`, `STATE#02#ap1`) alongside a **monotonically versioned lock item** (`version = version + 1`). Any out-of-order LWW conflict is immediately surfaced via **DynamoDB Streams** (`conflict-detector` Lambda) and reconciled against authoritative bank state.

### 3.2 Transaction Ordering Without Global Locks
* **Hybrid Logical Clocks (HLC) + UUIDv7:** Every transaction receives a **UUIDv7** (millisecond time-ordered + random entropy) and an **HLC timestamp** (`physical_ms + logical_counter + region_id`).
* **Per-Merchant Total Order (Not Global Total Order):** Payments across *different* merchants commute and do not require global serialization. Within a single merchant account, sticky routing keeps 99.9% of writes in one region; **payouts/settlements** (which debit a merchant's escrow ledger) run through an **epoch-fenced single leader** (`settlement-engine` holding a DynamoDB/S3 distributed lease) so two regions never concurrently disburse the same escrow balance.

### 3.3 Mid-Transaction Failure & Cross-Region Retry Flow
If Mumbai dies mid-transaction (`t = 80 ms` after dispatching `ReqPay` to NPCI, before returning HTTP `200` to the merchant), the exact deterministic state transitions prevent silent money loss or double debits:
1. **Failure Before Rail Dispatch (`t = 0–40 ms`):** `payment-api` crashes before calling NPCI or Card Acquirer. The merchant SDK receives a TCP reset / `2s` connect timeout (`connectTimeout=2000ms`), backs off with jitter, and retries with the identical `Idempotency-Key`. Route 53 routes the retry to `ap-south-2`. Hyderabad finds either no record or `STATE=INITIATED` (`not dispatched`), acquires the DynamoDB conditional lock, and processes the transaction cleanly **exactly once**.
2. **Failure After Rail Dispatch, Before Bank Response (`t = 40–150 ms`):** Mumbai already transmitted `ReqPay` over its Transit Gateway VPN; customer funds may be debited at the issuing bank while the merchant socket times out (`5s` read timeout). When the merchant retries against Hyderabad, `ap-south-2` reads `STATE=DISPATCHED_TO_RAIL` from DynamoDB Global Tables (`< 1s` sync) and **refuses to send a duplicate debit**. Instead, `transaction-processor` invokes **NPCI `ReqChkTxn`** (or Acquirer Status Inquiry) over Hyderabad's TGW VPN, captures the authoritative `SUCCESS`/`FAILED` bank status within `15–45s`, commits Aurora, and fires the merchant webhook.
3. **Failure Within the Sub-Second Replication Gap (`< 500 ms` pre-crash):** If Mumbai dispatched `ReqPay` and crashed within the `< 1s` DynamoDB replication window before `DISPATCHED_TO_RAIL` reached Hyderabad, sticky merchant affinity flags any failover-window retry (`X-Retry-Count >= 1` within `5s` of primary region health drop) for a mandatory **pre-dispatch `ReqChkTxn` check by `merchant_order_id`** before opening a new bank leg—eliminating double-debits even inside the sub-second async window.
4. **Failure After Aurora Commit, Before HTTP `200` (`t = 150–175 ms`):** Mumbai committed `CAPTURED` to Aurora + DynamoDB, then dropped the client TCP socket. Hyderabad reads `STATE=CAPTURED` from DynamoDB and **immediately returns the idempotent `200 OK` receipt** without touching the customer's bank account again.

### 3.4 DynamoDB Streams Conflict Detection & Audit Trail
Even with append-only state items and composite keys (`MERCHANT#<id>#IDEM#<key>`), PaySecure deploys an automated **Conflict Detector Lambda** attached to **DynamoDB Streams (`NEW_AND_OLD_IMAGES`)** in both `ap-south-1` and `ap-south-2`. Whenever an item update triggers cross-region LWW overwrite resolution (`old.region != new.region` within `5 seconds` and `old.state_seq >= new.state_seq`), the detector:
* Emits a high-priority Prometheus metric (`dynamodb_global_lww_conflicts_total`) and P2 alert if rate exceeds `5/min`.
* Pushes the conflicted `(merchant_id, idempotency_key)` onto Kafka topic `tx-conflict-recon`, where `reconciliation-worker` verifies authoritative rail state against NPCI/Acquirer APIs within `60 seconds` and corrects any stale projection.

---

## 4. Regional Component Behaviour & Settlement Reconciliation

### 4.1 ElastiCache Redis & Amazon MSK in Active-Active
* **ElastiCache Redis:** Because ElastiCache Global Datastore only allows a *single writable region*, Active-Active deploys **two independent regional Redis Cluster-Mode clusters** (`ap-south-1` and `ap-south-2`):
  * **Merchant Config Cache:** Populated via DynamoDB Streams fan-out to both regional Redis clusters (`< 1s` sync).
  * **Rate Limiting:** Each merchant's global rate limit `R` is split `60% / 60%` across both regions (slight 20% burst tolerance) or synchronized asynchronously every `5s`, avoiding cross-region Redis write RTT (`+20 ms`).
* **Amazon MSK (Kafka) Bi-Directional Replication:**
  * To prevent infinite replication loops and offset collisions in MirrorMaker 2 / MSK Replicator, topics are **region-prefixed**: Mumbai produces to `ap1.tx-events`, Hyderabad produces to `ap2.tx-events`.
  * MSK Replicator mirrors `ap1.* → ap-south-2` and `ap2.* → ap-south-1` (`~45 MB/s` peak cross-region bandwidth).

### 4.2 Global Settlement Reconciliation Engine & Latency Budget Verification
Because transactions for a given merchant could be processed in both Mumbai (`ap1.tx-events`) and Hyderabad (`ap2.tx-events`) during a regional failover or traffic shift:
1. **`settlement-engine` Consumes Merged Stream:** Reads both `ap1.tx-events` and `ap2.tx-events` into a unified staging partition keyed by `(settlement_date, merchant_id, idempotency_key)`.
2. **Deduplication & Rail Matching:** Deduplicates on `(idempotency_key, rrn_utr)` and joins 100% against NPCI/Card Acquirer T+0 clearing files in S3.
3. **Single Net Payout:** Emits one consolidated NEFT/IMPS settlement instruction per merchant per cycle, guaranteeing zero double-settlements.
4. **Cross-Region Latency Verification:** Under Option B (Cell-Sharded Active-Active), normal write paths remain completely intra-region (`180 ms` P99, `120 ms` headroom under NPCI's `300 ms` limit). Even if a merchant's request is routed cross-region during a cell migration using Aurora Write Forwarding (`+20 ms` RTT + `~15 ms` session read consistency = `215 ms` P99), total latency stays **`85 ms` below the NPCI UPI ceiling**.

### 4.3 Security & PCI DSS CDE Parity in Active-Active
Operating active CDE workloads (`tokenisation-service`) in both `ap-south-1` and `ap-south-2` requires strict bidirectional security parity:
* **India-Locked KMS MRK (`mrk-*`):** Card tokens encrypted in Mumbai decrypt instantaneously in Hyderabad using identical key material replicated solely between `ap-south-1` and `ap-south-2`.
* **Dual-Active GuardDuty & CloudTrail Aggregation:** Security logs from both regions feed an immutable S3 Object Lock SIEM bucket in `ap-south-2`, ensuring an incident in Mumbai never blinds forensic visibility.
* **Zero Cross-Border Spillover:** Even under Active-Active traffic spikes, AWS Organizations SCPs prohibit provisioning compute or storage outside Indian regions (`ap-south-1`, `ap-south-2`), with Singapore (`ap-southeast-1`) strictly limited to static `status.paysecure.in` fallback.

---

## 5. Split-Brain Behaviour, Tertiary Option & Limitations

* **Network Partition (`RB-05`):** If the inter-region link between Mumbai and Hyderabad breaks while both regions remain reachable from the internet, **Quorum Witness Fencing** (Route 53 health + S3 Witness Lock) suspends new **merchant payouts** in the non-quorum region and caps unverified retries until the link heals, keeping worst-case 3-minute peak duplicate attempt exposure bounded (see `docs/bcrb-defense.md` Challenge 3).
* **Tertiary Option (`ap-southeast-1` Singapore):** Even under Active-Active, Singapore never receives Cardholder Data, Transaction Data, or Merchant Data—only static `status.paysecure.in` and redacted operational telemetry.
* **Why Active-Active Is Deferred to Phase 2 (2027–2028):**
  1. **Cost:** Full dual-region 24-node EKS + dual MSK + DynamoDB rWCU + cross-region data transfer drives infrastructure spend to **`1.92x` (`₹15.36 Cr/yr`)**, breaching the board's **`1.40x` (`₹11.20 Cr/yr`)** Q3 2026 budget ceiling by `₹4.16 Cr/yr`.
  2. **Team Capacity:** Operating dual-active distributed consensus, bi-directional Kafka, and split-brain reconciliation sustainably requires **12–14 platform engineers** (PaySecure currently has **8**).
  3. **Optimal Timing:** At 2–3x growth (`1,500 Cr/day`, `3,600 Peak TPS`), single-writer Aurora becomes a scaling bottleneck anyway—making **Cell-Sharded Active-Active** the exact right Phase-2 evolution once volume and platform headcount justify it.

---

## 6. 2-Year Scaling Blueprint (`500 Cr/day` → `1,500 Cr/day` | `9.6M tx/day` | `3,600 Peak TPS`)

When PaySecure triples transaction volume over the next 24 months (**BCRB Challenge 10**), the stateless EKS, DynamoDB Global Tables, ElastiCache Redis, and MSK tiers scale horizontally without architectural rewrites. The primary scaling bottleneck is a **single monolithic Aurora PostgreSQL writer** saturating at `~50,000+` combined OLTP + evening settlement write IOPS and row-level locks on hot merchant settlement ledgers.

To transition smoothly into **Cell-Sharded Active-Active** without a "big bang" rewrite:
1. **Cell Partitioning Key (`hash(merchant_id) % 8`):** Split PaySecure's 45,000+ merchants across **8 isolated PostgreSQL database cells** (`Cells 1–4` primary in `ap-south-1`, `Cells 5–8` primary in `ap-south-2`, each with its cross-region Aurora Global DB read-replica standby in the peer region).
2. **Zero Cross-Cell Distributed Locks:** Because every merchant's transactions, refunds, and escrow balances live inside a single cell, ACID transactions remain 100% local (`0 ms` cross-region write latency) while bounding any single-cell failure blast radius to **12.5%** of merchant traffic.
3. **Incremental Cutover via `Zero-Downtime Migration`:** Merchants migrate cell-by-cell (`docs/09-advanced-sandbox/zero-downtime-region-migration.md`) using CDC shadow-writes and checksum parity verification, completing the transition to true Active-Active cleanly once platform engineering reaches **14 SREs**.
