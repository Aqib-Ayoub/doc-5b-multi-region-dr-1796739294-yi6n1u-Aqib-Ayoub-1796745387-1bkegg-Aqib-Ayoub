# Zero-Downtime Proactive Region Migration (`docs/09-advanced-sandbox/`)

> **Sandbox Topic (+20 Bonus):** Proactive, planned zero-downtime migration of 100% live production traffic between `ap-south-1` (Mumbai) and `ap-south-2` (Hyderabad) for quarterly DR drills, planned AWS maintenance, or post-incident failback—achieving **0 ms downtime** and **RPO = 0**.

---

## 1. Planned Migration vs. Unplanned Disaster Failover

Unlike an unplanned outage (`RB-01`, where Mumbai is dead and `<= 3m 15s` RTO applies), a **Proactive Zero-Downtime Migration** leverages healthy control planes in both regions:
* **Aurora Global DB Managed Switchover (`aws rds switchover-global-cluster` / `failover-global-cluster`):** Waits for `ap-south-2` to catch up to **exact LSN parity (`RPO = 0`)** before atomically swapping writer roles (`~15–25s` brief read-only pause absorbed by RDS Proxy queuing, zero dropped transactions).
* **Route 53 Weighted Canary Shifting:** Gradually moves merchant DNS resolution (`10% → 25% → 50% → 100%`) while cross-region private VPC peering lets pods in *either* region talk cleanly to the single active Aurora writer (`+20 ms` RTT during the 10-minute transition window = `200 ms` P99 `< 300 ms` NPCI ceiling!).

---

## 2. Step-by-Step Blue-Green / Weighted Canary Migration Timeline (Total = 45 Minutes)

```mermaid
gantt
    title Zero-Downtime Region Migration (ap-south-1 -> ap-south-2) | 0 Dropped Tx
    dateFormat mm
    axisFormat %M min

    section Pre-Flight & Warm-Up (0-15m)
    Scale ap-south-2 EKS to 100% & Warm Redis      :done, p1, 00, 10
    Verify Lag < 200ms & Checksum Parity          :done, p2, 10, 15

    section Canary Traffic Shift (15-30m)
    Route 53 Weighted 10% -> ap-south-2 (Cross-Write) :active, c1, 15, 20
    Route 53 Weighted 50% -> ap-south-2               :active, c2, 20, 25
    Managed Aurora Global Switchover (RPO=0, ~20s)    :crit, db, 25, 27
    ElastiCache + MSK Producer Cutover                :active, c3, 27, 30

    section Full Cutover & Soak (30-45m)
    Route 53 Weighted 100% -> ap-south-2              :done, f1, 30, 35
    Reverse MSK Replicator (ap2 -> ap1) & Soak Test   :done, f2, 35, 45
```

### Detailed Phase Execution
1. **T-15m to T-0 (Pre-Flight Sync & Capacity Verification):**
   * Scale `ap-south-2` EKS cluster to `24` nodes (`100%` capacity) and verify ECR image SHA parity with `ap-south-1`.
   * Confirm `AuroraGlobalDBReplicationLag < 200 ms`, `DynamoDB ReplicationLatency < 500 ms`, `ElastiCache GlobalDatastoreReplicationLag < 1,000 ms`, and `MSKReplicatorLagMessages < 500`.
   * Lower Route 53 record TTL temporarily from `30s` to `10s` (`T-10m`).
2. **T+0 to T+10m (Canary Compute Shift: `10% → 50%` Weighted DNS):**
   * Enable weighted Route 53 routing: `90% ap-south-1 / 10% ap-south-2` for `5 minutes`, then `50% / 50%`.
   * During this window, `ap-south-2` pods connect to `ap-south-1` Aurora writer across VPC peering (`+20 ms` RTT → `200 ms` P99, still 100 ms under NPCI's 300 ms cap) **or** use Aurora Write Forwarding—so **both regions commit to the exact same single ACID database (`0` split-brain!)**.
3. **T+10m to T+12m (Zero-Data-Loss Managed Database & Cache Switchover):**
   * RDS Proxy pauses new checkout writes for `< 15–20 seconds` (held in proxy queue, `0` client errors!) while executing:
     ```bash
     aws rds switchover-global-cluster --global-cluster-identifier paysecure-global \
       --target-db-cluster-identifier arn:aws:rds:ap-south-2:123456789012:cluster:paysecure-secondary
     ```
   * Simultaneously execute `aws elasticache failover-global-replication-group` (`ap-south-2` becomes writable Redis Primary).
4. **T+12m to T+15m (100% Traffic Cutover):**
   * Shift Route 53 weighted routing to `0% ap-south-1 / 100% ap-south-2`, eliminating the temporary `+20 ms` cross-region DB RTT.
   * Reverse MSK Replicator direction (`ap-south-2 → ap-south-1`) and verify `ap-south-1` is now cleanly replicating as a passive secondary reader (`RPO < 1s`).
5. **T+15m to T+30m (Verification & Soak):**
   * Confirm P99 latency `<= 190 ms`, 2xx rate `>= 99.9%`, and `COUNT(*)` / `SUM(amount)` parity across both Aurora clusters. Restore Route 53 TTL to `30s`.

---

## 3. Automated Rollback Triggers
At any point prior to `T+12m` (DB switchover), rollback is **instantaneous (`< 15s`)** simply by resetting Route 53 weights to `100% ap-south-1 / 0% ap-south-2`. Post-switchover rollback triggers automatically if:
* `PaymentAPISuccessRate < 99.5%` for `60s`, OR
* `P99 Latency > 260 ms` for `60s`, OR
* Any `AuroraGlobalDBReplicationLag` back to `ap-south-1` stalls `> 10s`.
Because `ap-south-1` remains synced as a healthy secondary reader, `aws rds switchover-global-cluster` reverses writer authority back to Mumbai in `~20 seconds` with **`RPO = 0`**.
