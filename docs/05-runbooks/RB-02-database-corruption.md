# RB-02: Database Corruption (`paysecure-primary` Aurora PostgreSQL)

> **RTO Target:** `< 15–30m` for targeted PITR restoration / surgical ledger repair (`< 4h` RBI ceiling) | **RPO Target:** `0` financial discrepancy via T+0 bank reconciliation | **Criticality:** P1-Critical (26 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-02` |
| **Scenario Name** | Logical Database Corruption (4,800 Transaction Status Updates Over Last 15 Min) |
| **Category** | `data` |
| **Severity Classification** | `P1 - Critical` |
| **Affected Components** | Aurora PostgreSQL `paysecure-primary` (`ap-south-1`), replicated `paysecure-secondary` (`ap-south-2`), `transaction-processor`, `settlement-engine`, `reconciliation-worker` |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **Prometheus (`paysecure`)** | `LedgerInvariantViolation` | `abs(ledger_debit_sum - ledger_credit_sum)` or anomalous `FAILED->CAPTURED` transitions | `> 0` rows in 1m window |
| **CloudWatch (`ap-south-1`)** | `AuroraCorruptionAnomaly` | `SettlementStatusMismatchRate` | `> 0.5%` for 2 consecutive 60s checks |
| **App Alert** | `BadDeployRegression` | Spike in SQL constraint/invalid state updates post-release | `> 100 invalid transitions/min` |

---

## 3. Impact Assessment

* **Scope:** ~**4,800 transaction status updates** over the last 15 minutes (`~₹75 lakh – ₹1.20 Cr` GMV in corrupted status records; risk of false merchant settlements or erroneous customer refunds).
* **Replication Hazard:** Because Aurora Global Database replicates storage changes in `< 1s`, the corrupted updates have **already replicated** to `paysecure-secondary` in `ap-south-2`—simple regional failover will **NOT** fix logical corruption!
* **Regulatory Exposure:** **RBI Master Direction** (mandatory notification if data loss or incorrect settlement occurs); **IT Act Sec 43A**; **NPCI** settlement accuracy obligations.

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: Corruption Containment, PITR vs. Surgical Repair & Quarantine

```mermaid
flowchart TD
    A["Alert: ~4,800 Corrupted Tx Status Updates Detected"] --> B{"Step 2: Is faulty deployment still writing bad updates?"}
    B -- "YES" --> C["Roll back offending deployment immediately"]
    B -- "NO (One-time script)" --> D["Freeze settlement-engine payouts immediately"]
    C --> D
    D --> E{"Step 5: Did corruption replicate to ap-south-2?"}
    E -- "YES (lag < 15m)" --> F["Do NOT failover! Restore PITR clone from T-16m"]
    E -- "NO (lag > 15m or paused)" --> G["Quarantine ap-south-2 before catch-up"]
    F --> H{"Step 9: Are corrupted rows isolated to 1 table/15m window (<10k rows)?"}
    H -- "YES (Surgical merge possible)" --> I["Restore PITR clone alongside prod -> SQL Diff & Patch (~12m)"]
    H -- "NO (Widespread multi-table corruption)" --> J["Full PITR Cluster Swap + Replay MSK Kafka 15m Events (~25m)"]
```

1. **Step 1 (`0–30s` | `Incident Commander`):** Page DBA on rotation & halt `settlement-engine` CronJobs/consumers immediately so corrupted statuses are **never** disbursed to merchant bank accounts!
   ```bash
   kubectl --context paysecure-prod -n paysecure scale deployment/settlement-engine --replicas=0
   ```
2. **Step 2 (`30–60s` | `Primary On-Call SRE`):** Identify and roll back any recent `transaction-processor` or migration deployment within the last 30 minutes.
   ```bash
   kubectl --context paysecure-prod -n paysecure rollout history deployment/transaction-processor
   kubectl --context paysecure-prod -n paysecure rollout undo deployment/transaction-processor
   ```
3. **Step 3 (`60–90s` | `DBA on Rotation`):** Prevent further replication propagation of a still-running bad batch by revoking write privileges on the offending microservice role or terminating long-running buggy transactions.
   ```bash
   psql -h paysecure-primary.cluster-xxxx.ap-south-1.rds.amazonaws.com -U admin -d paysecure -c \
     "SELECT pid, usename, state, left(query,80) FROM pg_stat_activity WHERE state = 'active' AND now() - query_start > interval '5 seconds';"
   ```
4. **Step 4 (`90–120s` | `DBA on Rotation`):** Take an immediate manual snapshot of `paysecure-primary` (`pre-remediation-evidence`) before any repair writes for forensic & RBI audit evidence.
   ```bash
   aws rds create-db-cluster-snapshot --region ap-south-1 \
     --db-cluster-identifier paysecure-primary \
     --db-cluster-snapshot-identifier paysecure-corrupt-forensic-$(date +%Y%m%d%H%M)
   ```

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `DBA on Rotation`):** Determine exact corruption blast radius (timestamp boundary, affected row count, affected merchants) using immutable `tx_audit_log` / MSK `tx-events`.
   ```sql
   SELECT date_trunc('minute', updated_at) AS min_bucket, status, count(*)
   FROM transactions
   WHERE updated_at >= now() - interval '25 minutes'
   GROUP BY 1, 2 ORDER BY 1 DESC;
   ```
6. **Step 6 (`3–4m` | `DBA on Rotation`):** Verify whether `paysecure-secondary` in `ap-south-2` already ingested the corrupted WAL records (expected YES because lag < 1s).
   ```bash
   aws cloudwatch get-metric-statistics --region ap-south-2 --namespace AWS/RDS \
     --metric-name AuroraGlobalDBReplicationLag \
     --dimensions Name=DBClusterIdentifier,Value=paysecure-secondary \
     --start-time "$(date -u -d '20 minutes ago' +%Y-%m-%dT%H:%M:%S)" \
     --end-time "$(date -u +%Y-%m-%dT%H:%M:%S)" --period 60 --statistics Maximum
   ```
7. **Step 7 (`4–5m` | `Data Engineer`):** Confirm MSK Kafka topic `tx-events` retains clean pre-corruption and current event payloads (`7-day` retention) to reconstruct valid states.
   ```bash
   kafka-consumer-groups.sh --bootstrap-server "$MSK_BOOTSTRAP" --group settlement-processor --describe
   ```

---

## 6. Recovery & Surgical Remediation Procedure (5–20 Minutes)

8. **Step 8 (`5–6m` | `DBA on Rotation`):** Launch an **Aurora Point-in-Time Recovery (PITR) clone** restored to `T - 16 minutes` (strictly prior to corruption onset) using fast-clone or full-copy.
   ```bash
   RESTORE_TS=$(date -u -d '16 minutes ago' +%Y-%m-%dT%H:%M:%SZ)
   aws rds restore-db-cluster-to-point-in-time --region ap-south-1 \
     --source-db-cluster-identifier paysecure-primary \
     --db-cluster-identifier paysecure-pitr-recovery \
     --restore-to-time "$RESTORE_TS" --restore-type copy-on-write
   ```
9. **Step 9 (`6–9m` | `DBA on Rotation`):** Attach a compute instance to `paysecure-pitr-recovery` so SQL queries can read pre-corruption ground truth (`~3–4 min` AWS SLA for copy-on-write clone).
   ```bash
   aws rds create-db-instance --region ap-south-1 \
     --db-instance-identifier paysecure-pitr-reader \
     --db-cluster-identifier paysecure-pitr-recovery \
     --db-instance-class db.r6g.2xlarge --engine aurora-postgresql
   aws rds wait db-instance-available --region ap-south-1 --db-instance-identifier paysecure-pitr-reader
   ```
10. **Step 10 (`9–11m` | `DBA on Rotation`):** Decision Gate — confirm corruption is isolated to the `~4,800` status rows (surgical diff repair) rather than systemic multi-table schema damage (full cluster swap).
    ```sql
    SELECT count(*) AS corrupted_count
    FROM prod.transactions p
    JOIN pitr.transactions r ON p.tx_id = r.tx_id
    WHERE p.updated_at >= now() - interval '20 minutes' AND p.status IS DISTINCT FROM r.status;
    ```
11. **Step 11 (`11–13m` | `DBA on Rotation`):** Export authoritative pre-corruption rows from `paysecure-pitr-recovery` AND authoritative rail states from DynamoDB Global Table / MSK `tx-events` into a staging table `corrupted_tx_repair`.
    ```bash
    pg_dump -h paysecure-pitr-recovery.cluster-xxxx.ap-south-1.rds.amazonaws.com -U admin -d paysecure \
      --table=transactions --data-only -f /tmp/pitr_tx_snapshot.sql
    ```
12. **Step 12 (`13–15m` | `Data Engineer`):** Reconcile each of the ~4,800 impacted transactions against **authoritative NPCI `ReqChkTxn` & Acquirer Bank status** (not blindly reverting 15 minutes of valid newer transactions!).
    ```bash
    kubectl --context paysecure-prod -n paysecure exec deploy/reconciliation-worker -- \
      python3 /app/reconcile_window.py --from-minutes 20 --source-truth bank_api,pitr_clone --dry-run
    ```
13. **Step 13 (`15–17m` | `DBA on Rotation`):** Execute idempotent, transactional batch repair (`500 rows/tx`) inside `paysecure-primary`, writing every repair audit trail record to `tx_repair_audit`.
    ```bash
    kubectl --context paysecure-prod -n paysecure exec deploy/reconciliation-worker -- \
      python3 /app/reconcile_window.py --from-minutes 20 --source-truth bank_api,pitr_clone --apply
    ```
14. **Step 14 (`17–18m` | `DBA on Rotation`):** Confirm repaired rows have replicated cleanly (`< 1s`) to `paysecure-secondary` in `ap-south-2` with zero mismatch.
    ```bash
    aws rds describe-global-clusters --region ap-south-1 --global-cluster-identifier paysecure-global
    ```
15. **Step 15 (`18–19m` | `Primary On-Call SRE`):** Restore `settlement-engine` only after `0` invariant errors are confirmed.
    ```bash
    kubectl --context paysecure-prod -n paysecure scale deployment/settlement-engine --replicas=4
    ```
16. **Step 16 (`19–20m` | `DBA on Rotation`):** Delete temporary `paysecure-pitr-recovery` clone only after verification passes (keep forensic snapshot for 90 days).

---

## 7. Communication Protocol

17. **Step 17 (`T+3m` | `Incident Commander`):** Internal Engineering Notification:
    > **Subject:** `[P1-Critical] Database Logical Corruption (transactions table) - Incident #{incident_id}.` **Status:** Investigating/Mitigating. **Impact:** ~4,800 tx status updates corrupted over 15m; settlement payouts paused. **Actions:** Faulty rollout reverted; Aurora PITR clone restoring; bank reconciliation active. **ETA:** `20m`. **IC:** `{name}`.
18. **Step 18 (`T+10m` | `Merchant Relations Lead`):** Merchant Advisory (if settlement cycle delayed):
    > **Subject:** `PaySecure Service Advisory - {date}.` Dear Merchant Partner, we detected a data-integrity anomaly affecting a subset of transaction status updates between `{start_IST}` and `{end_IST}`. Live payment acceptance remains **100% operational** across all rails. T+0 settlements are paused briefly for verification and will resume by `{time_IST}`.
19. **Step 19 (`T+60m` | `Compliance Head`):** Regulatory Notification (RBI DPSS — required if any customer/merchant funds misrouted or data unrecoverable):
    > **To:** RBI DPSS. **From:** PaySecure Gateway Private Limited (PPA Licence: `{number}`). **Classification:** P1-Critical Data Integrity Incident. **Impact:** 4,800 records affected, 100% reconciled via Aurora PITR + bank APIs with **₹0 permanent financial loss**.

---

## 8. Verification and Validation

20. **Step 20 (`DBA on Rotation`):** Run ledger balance invariant SQL check across both `paysecure-primary` (`ap-south-1`) and `paysecure-secondary` (`ap-south-2`):
    ```sql
    SELECT count(*) AS mismatches FROM transactions t
    JOIN bank_settlement_truth b ON t.tx_id = b.tx_id
    WHERE t.status <> b.authoritative_status AND t.updated_at >= now() - interval '30 minutes';
    ```
21. **Step 21 (`Primary On-Call SRE`):** Verify `https://api.paysecure.in/health/deep` returns `200`, synthetic transaction passes, and Grafana **Incident Response Dashboard** shows `0` invariant violations.

---

## 9. Rollback Procedure

22. **Step 22 (`DBA on Rotation`):** If surgical patch introduced regressions, halt `payment-api` writes briefly (`HTTP 503` maintenance, `< 2m`), swap endpoint to a full PITR cluster restored cleanly to `T-16m`, and replay all valid 15-minute `tx-events` from MSK Kafka (`kafka-replay-tool.py --from-timestamp`).
23. **Step 23 (`Primary On-Call SRE`):** Verify RDS Proxy re-binds to the swapped cluster endpoint and resume `payment-api`.

---

## 10. Post-Incident Review

24. **Step 24 (`IC + Lead Dev`):** Complete 5-Whys RCA focusing on why the software bug bypassed pre-prod schema/invariant tests and CI/CD canary checks.
25. **Step 25 (`DBA`):** Add PostgreSQL `CHECK` / state-machine trigger constraints preventing illegal backward status transitions (`CAPTURED -> INITIATED`) at the DB engine level.
26. **Step 26 (`Compliance Head`):** Complete RBI/PCI audit closure log, verify merchant bank reconciliation sign-off (`₹0` discrepancy), and schedule chaos test in Month 11.
