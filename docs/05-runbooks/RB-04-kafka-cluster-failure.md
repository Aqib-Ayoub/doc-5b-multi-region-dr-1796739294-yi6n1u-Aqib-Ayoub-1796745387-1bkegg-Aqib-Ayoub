# RB-04: MSK Kafka Cluster Failure (`ap-south-1` Quorum/Disk Loss)

> **RTO Target:** `< 5m` for payment continuity (via transactional DB outbox bypass) / `< 25m` for Kafka cluster recovery | **RPO Target:** `0` lost payment events | **Criticality:** P2-High / P1-Escalating (22 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-04` |
| **Scenario Name** | Amazon MSK Kafka Cluster Complete Failure (Broker Disk Corruption / Quorum Loss) |
| **Category** | `infrastructure` |
| **Severity Classification** | `P2 - High` (escalates to `P1 - Critical` if settlement delay > 30m) |
| **Affected Components** | Amazon MSK `paysecure-msk-primary` (`ap-south-1`, 6 brokers, 50k msg/s peak), `transaction-processor`, `settlement-engine`, `webhook-dispatcher`, `audit-logger`, MSK Replicator |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **CloudWatch (`ap-south-1`)** | `MSKOfflinePartitions` | `AWS/Kafka` `OfflinePartitionsCount` | `> 0` for `60s` |
| **CloudWatch (`ap-south-1`)** | `MSKActiveControllerMissing` | `AWS/Kafka` `ActiveControllerCount` | `!= 1` for `60s` |
| **Prometheus (`paysecure`)** | `KafkaProducerErrorSpike` | `kafka_producer_record_error_rate` in `transaction-processor` | `> 1%` for `30s` |
| **CloudWatch (`ap-south-2`)** | `MSKReplicatorLagHigh` | `MSKReplicatorLagMessages` | `> 10,000` msgs for `5m` |

---

## 3. Impact Assessment

* **Downstream Impact:** `webhook-dispatcher` (merchant callbacks delayed), `settlement-engine` (evening batch triggers stalled), `notification-service` (SMS/email receipts delayed), and `audit-logger` (S3 audit stream buffered).
* **Live Payment Impact:** **Protected by Transactional Outbox Pattern** — if Kafka fails, `transaction-processor` writes events directly into Aurora `event_outbox` table (`+3 ms` latency, zero payment failures!).
* **Regulatory Exposure:** PCI DSS Req 10.2 (audit log continuity), RBI notification required **only if** T+0 merchant settlement breaches SLA window.

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: Kafka Outage Bypass & Recovery vs. Cross-Region Cutover

```mermaid
flowchart TD
    A["Alert: OfflinePartitionsCount > 0 / ActiveControllerCount != 1"] --> B{"Step 2: Is MSK cluster state DEGRADED vs FAILED?"}
    B -- "1-2 Brokers Down (Quorum Intact)" --> C["Branch 1: Trigger Broker Reboot/Replace; Monitor ISR Catch-Up"]
    B -- "Quorum Lost / >= 3 Brokers Down" --> D["Step 4: Enable Aurora Transactional Outbox Bypass Flag"]
    D --> E{"Step 6: Is Aurora Write IOPS < 75% with outbox enabled?"}
    E -- "YES (OLTP Protected)" --> F{"Step 8: Can ap-south-1 MSK recover < 15m?"}
    E -- "NO (Aurora saturated at peak)" --> G["Branch 2: Cut over MSK Producers to ap-south-2 DR MSK Cluster"]
    F -- "YES (Broker disk/AWS heal)" --> H["Branch 3: Repair MSK in ap-south-1 + Replay Outbox"]
    F -- "NO (Unrecoverable cluster)" --> I["Branch 4: Provision Fresh MSK / Switch Producers to ap-south-2 + Replay"]
```

1. **Step 1 (`0–30s` | `Primary On-Call SRE`):** Activate **Queue Bypass Mode (`KAFKA_OUTBOX_FALLBACK=true`)** in `transaction-processor` so live payments continue committing events safely to Aurora's `event_outbox` table without blocking checkout.
   ```bash
   kubectl --context paysecure-prod -n paysecure patch configmap feature-flags \
     --type merge -p '{"data":{"KAFKA_OUTBOX_FALLBACK":"true"}}'
   ```
2. **Step 2 (`30–60s` | `Primary On-Call SRE`):** Inspect MSK cluster state and active broker count in `ap-south-1`.
   ```bash
   aws kafka describe-cluster-v2 --region ap-south-1 \
     --cluster-arn arn:aws:kafka:ap-south-1:123456789012:cluster/paysecure-primary/uuid \
     --query 'ClusterInfo.{State:State,Brokers:Provisioned.NumberOfBrokerNodes}'
   ```
3. **Step 3 (`60–90s` | `Data Engineer`):** Check MSK Replicator status and exact offset watermark already safely replicated in `ap-south-2`.
   ```bash
   aws kafka list-replicators --region ap-south-2 \
     --query 'Replicators[?ReplicatorName==`paysecure-replicator`].[ReplicatorState,KafkaClustersSummary]' --output json
   ```
4. **Step 4 (`90–120s` | `Primary On-Call SRE`):** Confirm live `payment-api` 2xx success rate remains `>= 99.5%` under Aurora Outbox fallback.
   ```bash
   kubectl --context paysecure-prod -n paysecure logs deploy/transaction-processor --tail=50 | grep -i "outbox"
   ```

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `Data Engineer`):** List MSK cluster nodes and identify corrupted EBS volumes or failed controller brokers.
   ```bash
   aws kafka list-nodes --region ap-south-1 \
     --cluster-arn arn:aws:kafka:ap-south-1:123456789012:cluster/paysecure-primary/uuid \
     --query 'NodeInfoList[*].[NodeARN,BrokerNodeInfo.BrokerId,BrokerNodeInfo.CurrentBrokerSoftwareInfo]' --output table
   ```
6. **Step 6 (`3–4m` | `DBA on Rotation`):** Verify Aurora `db.r6g.2xlarge` CPU and `WriteIOPS` stay `< 75%` while absorbing `event_outbox` inserts.
   ```bash
   aws cloudwatch get-metric-statistics --region ap-south-1 --namespace AWS/RDS \
     --metric-name CPUUtilization --dimensions Name=DBClusterIdentifier,Value=paysecure-primary \
     --start-time "$(date -u -d '5 minutes ago' +%Y-%m-%dT%H:%M:%S)" \
     --end-time "$(date -u +%Y-%m-%dT%H:%M:%S)" --period 60 --statistics Average
   ```
7. **Step 7 (`4–5m` | `Data Engineer`):** Verify `ap-south-2` MSK DR cluster is healthy (`ACTIVE`) and inspect topics/consumer offsets.
   ```bash
   kafka-topics.sh --bootstrap-server "$DR_BOOTSTRAP" --list
   kafka-consumer-groups.sh --bootstrap-server "$DR_BOOTSTRAP" --group settlement-processor --describe
   ```

---

## 6. Recovery & Failover Procedure (5–20 Minutes)

8. **Step 8 (`5–8m` | `Data Engineer` | Branch 1 — Partial Broker Failure):** Reboot individual failed brokers (`1–2` nodes) if quorum still exists.
   ```bash
   aws kafka reboot-broker --region ap-south-1 \
     --cluster-arn arn:aws:kafka:ap-south-1:123456789012:cluster/paysecure-primary/uuid \
     --broker-ids "1" "2"
   ```
9. **Step 9 (`5–9m` | `Data Engineer` | Branch 2/4 — Complete Cluster Loss → Cut Over to `ap-south-2` MSK):** Scale `ap-south-2` MSK DR cluster from 3 → 6 brokers and point `ap-south-1` producers/consumers temporarily to `ap-south-2` MSK over Cross-Region VPC Peering (`+20 ms` async event latency, zero impact on OLTP `180 ms` P99!).
   ```bash
   aws kafka update-broker-count --region ap-south-2 \
     --cluster-arn arn:aws:kafka:ap-south-2:123456789012:cluster/paysecure-dr/uuid \
     --current-version K123456 --target-number-of-broker-nodes 6
   kubectl --context paysecure-prod -n paysecure patch configmap region-config \
     --type merge -p '{"data":{"kafka-bootstrap":"b-1.paysecuredr.xxxx.kafka.ap-south-2.amazonaws.com:9094"}}'
   ```
10. **Step 10 (`9–12m` | `Data Engineer`):** Pause broken MSK Replicator (`ap-south-1 → ap-south-2`) and deploy a clean replacement `ap-south-1` MSK cluster via Terraform (`modules/messaging`) if EBS/KRaft quorum cannot heal.
    ```bash
    terraform -chdir=configs/terraform apply -target=module.messaging.aws_msk_cluster.primary -auto-approve
    ```
11. **Step 11 (`12–14m` | `Primary On-Call SRE`):** Restart `webhook-dispatcher`, `settlement-engine`, `notification-service`, and `audit-logger` to bind to the active Kafka cluster (`ap-south-2` DR or rebuilt `ap-south-1`).
    ```bash
    kubectl --context paysecure-prod -n paysecure rollout restart \
      deployment/webhook-dispatcher deployment/settlement-engine deployment/audit-logger
    ```
12. **Step 12 (`14–18m` | `Data Engineer`):** Drain and replay all missed events stored in Aurora's `event_outbox` table (`WHERE published_to_kafka = false`) in chronological order (`batch = 5,000`).
    ```bash
    kubectl --context paysecure-prod -n paysecure exec deploy/transaction-processor -- \
      python3 /app/outbox_replayer.py --batch-size 5000 --deduplicate
    ```
13. **Step 13 (`18–20m` | `Primary On-Call SRE`):** Disable bypass mode (`KAFKA_OUTBOX_FALLBACK=false`) once Kafka producer error rate returns to `0%`.

---

## 7. Communication Protocol

14. **Step 14 (`T+3m` | `Incident Commander`):** Internal Engineering Notification:
    > **Subject:** `[P2-High] MSK Kafka Cluster Failure (ap-south-1) - Incident #{incident_id}.` **Status:** Mitigating. **Impact:** Live payment checkout 100% operational via Aurora outbox fallback; webhooks & audit streaming delayed. **Actions:** Rerouting MSK to `ap-south-2` DR cluster & replaying outbox. **ETA:** `20m`.
15. **Step 15 (`T+10m` | `Merchant Relations Lead`):** Merchant Advisory (only if webhook delay > 10m):
    > **Subject:** `PaySecure Service Advisory - {date}.` Dear Merchant Partner, live payments are 100% operational. Asynchronous webhook notifications are experiencing a ~10-minute delivery delay; all events are safely queued and will deliver automatically.
16. **Step 16 (`Conditional` | `Compliance Head`):** Notify RBI only if `settlement-engine` breaches T+0 bank cutoff window.

---

## 8. Verification and Validation

17. **Step 17 (`Data Engineer`):** Verify `OfflinePartitionsCount == 0`, `ActiveControllerCount == 1`, and consumer group lag draining monotonically across `settlement-processor` and `webhook-dispatcher`.
    ```bash
    kafka-consumer-groups.sh --bootstrap-server "$ACTIVE_BOOTSTRAP" --all-groups --describe
    ```
18. **Step 18 (`Primary On-Call SRE`):** Verify `SELECT count(*) FROM event_outbox WHERE published_to_kafka = false;` returns `0`, and synthetic test webhook delivers within `< 2s`.

---

## 9. Rollback Procedure

19. **Step 19 (`Data Engineer`):** If cutting producers to `ap-south-2` MSK saturates cross-region peering, immediately re-enable `KAFKA_OUTBOX_FALLBACK=true` in `transaction-processor` to protect OLTP checkout latency while MSK cluster rebuild completes locally in `ap-south-1`.
20. **Step 20 (`Primary On-Call SRE`):** Re-enable MSK Replicator (`ap-south-1 → ap-south-2`) once the rebuilt Mumbai cluster reaches `ACTIVE` state.

---

## 10. Post-Incident Review

21. **Step 21 (`Data Engineer`):** Reconstruct exact Kafka downtime window, count any duplicate webhook deliveries prevented by consumer idempotency, and execute 5-Whys RCA.
22. **Step 22 (`Compliance Head`):** Verify `audit-logger` S3 WORM log continuity (`0` missing audit sequence numbers) for PCI DSS Req 10 compliance.
