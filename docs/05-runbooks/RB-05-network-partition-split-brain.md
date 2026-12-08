# RB-05: Network Partition Between Regions (`ap-south-1` ↔ `ap-south-2` Split-Brain)

> **RTO Target:** `< 2m` to fence split-brain (< 5m ceiling) | **RPO Target:** `0` unmerged ledger divergence | **Criticality:** P1-Critical (25 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-05` |
| **Scenario Name** | Cross-Region Network Partition & Split-Brain Risk (`ap-south-1` ↔ `ap-south-2`) |
| **Category** | `infrastructure` |
| **Severity Classification** | `P1 - Critical` |
| **Affected Components** | AWS Transit Gateway Inter-Region Peering, Aurora Global DB replication, DynamoDB Global Tables sync, ElastiCache Global Datastore, MSK Replicator, S3 CRR |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **Prometheus (`ap-south-2`)** | `CrossRegionLinkSevered` | `cross_region_rtt_packet_loss_percent` AND external probes show `ap-south-1` ALB `UP` | `100%` loss for `20s` while `hc-mumbai-deep-api == HEALTHY` |
| **CloudWatch (`ap-south-2`)** | `AuroraReplStallWhilePrimaryAlive` | `AuroraGlobalDBReplicationLag > 5,000 ms` AND `hc-mumbai-deep-api == HEALTHY` | `2` consecutive checks (`120s`) |
| **CloudWatch (`ap-south-2`)** | `DynamoDBGlobalReplLag` | `ReplicationLatency > 1,000 ms` across 3 checks | `180s` |

---

## 3. Impact Assessment

* **Why This Is Subtle & Dangerous:** Unlike `RB-01` (where Mumbai is dead), here **both regions are alive to the internet** while the internal AWS inter-region fiber/peering link or replication channel is severed.
* **Exposure (If Active-Active):** At `1,200 TPS` peak over 3 minutes before fencing, up to `216,000` tx occur (`~₹1.01–₹1.69 Cr` cross-region retry duplicate exposure at 3–5% retry rate).
* **Exposure (In Hot-Standby Active-Passive):** **₹0 split-brain exposure** provided `ap-south-2` does **not** falsely promote itself while `ap-south-1` is healthy!

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: Partition vs. Region Failure & Split-Brain Fencing

```mermaid
flowchart TD
    A["Alert: Inter-Region Replication Halted / 100% Link Loss"] --> B{"Step 2: Do >= 2 external Route 53 checkers reach ap-south-1 ALB?"}
    B -- "NO (0/3 reach ap-south-1)" --> C["Branch 1: True Primary Region Failure -> Execute RB-01"]
    B -- "YES (ap-south-1 Healthy Externally)" --> D["Branch 2: Network Partition Confirmed! Lock ap-south-2 Promotion"]
    D --> E{"Step 5: Are we running Active-Passive or Active-Active?"}
    E -- "Active-Passive (Current)" --> F["Keep 100% Traffic in ap-south-1; Suppress Automated Failover"]
    E -- "Active-Active" --> G{"Step 7: Which region holds Witness Quorum (Route 53 + S3 Lock)?"}
    G -- "ap-south-1 Holds Quorum" --> H["Branch 3: Fence ap-south-2 (Read-Only + Drain Route 53 Weight=0)"]
    G -- "Both Isolated From Witness" --> I["Branch 4: Freeze Payouts in Both; Hold New Auth > 25k INR"]
    F --> J{"Step 9: Does Aurora/MSK replication lag recover < 10m?"}
    J -- "YES" --> K["Resume Normal Async Sync + Verify Checksums"]
    J -- "NO (Extended Link Severance > 10m)" --> L["Branch 5: Trigger AWS TGW Peering Rebuild / Direct Connect Reroute"]
```

1. **Step 1 (`0–20s` | `Automated / Primary On-Call SRE`):** **CRITICAL FIRST ACTION:** Engage automated **Failover Suppressor Lock** in `ap-south-2` Step Functions if Route 53 external probes still report `ap-south-1` as `HEALTHY`—preventing a catastrophic dual-writer split-brain promotion!
   ```bash
   aws ssm put-parameter --region ap-south-2 --name /paysecure/dr/failover-suppressed \
     --value "true" --type String --overwrite
   ```
2. **Step 2 (`20–45s` | `Primary On-Call SRE`):** Verify Route 53 health check observations from outside India (`ap-southeast-1`, `eu-west-1`, `us-east-1`) to distinguish partition from `RB-01`.
   ```bash
   aws route53 get-health-check-status --health-check-id hc-mumbai-deep-api \
     --query 'HealthCheckObservations[*].[Region,StatusReport.Status]' --output table
   ```
3. **Step 3 (`45–75s` | `Network Engineer`):** Test cross-region VPC/TGW peering path between `10.10.0.0/16` (`ap-south-1`) and `10.20.0.0/16` (`ap-south-2`).
   ```bash
   aws ec2 describe-transit-gateway-peering-attachments --region ap-south-1 \
     --query 'TransitGatewayPeeringAttachments[*].[TransitGatewayAttachmentId,State]' --output table
   ```
4. **Step 4 (`75–120s` | `Incident Commander`):** Declare `P1-Critical Inter-Region Partition` and enforce **Single-Authority Rule (`ap-south-1` authoritative)**.

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `DBA on Rotation`):** Measure exact Aurora Global DB lag and verify `ap-south-2` has **not** promoted (`IsWriter == false`).
   ```bash
   aws rds describe-global-clusters --region ap-south-1 --global-cluster-identifier paysecure-global \
     --query 'GlobalClusters[0].GlobalClusterMembers[*].[DBClusterArn,IsWriter]' --output table
   ```
6. **Step 6 (`3–4m` | `Data Engineer`):** Check DynamoDB Global Table replication queue backlog & MSK Replicator error logs.
   ```bash
   aws cloudwatch get-metric-statistics --region ap-south-1 --namespace AWS/DynamoDB \
     --metric-name ReplicationLatency --dimensions Name=TableName,Value=paysecure-idempotency-sessions Name=ReceivingRegion,Value=ap-south-2 \
     --start-time "$(date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%S)" --end-time "$(date -u +%Y-%m-%dT%H:%M:%S)" --period 60 --statistics Maximum
   ```
7. **Step 7 (`4–5m` | `Primary On-Call SRE`):** Verify if any split-brain writes accidentally occurred in `ap-south-2` (Active-Active mode check).
   ```bash
   psql -h paysecure-secondary.cluster-xxxx.ap-south-2.rds.amazonaws.com -U readonly -d paysecure -c \
     "SELECT count(*) FROM transactions WHERE region_origin = 'ap-south-2' AND created_at >= now() - interval '10 minutes';"
   ```

---

## 6. Containment, Fencing & Dataset Merge Procedure (5–15 Minutes)

8. **Step 8 (`5–7m` | `Network Engineer` | Active-Active Branch):** If operating in Active-Active, fence `ap-south-2` immediately by setting Route 53 weight to `0` for `ap-south-2` (`dr-alb`) and flipping `ap-south-2` `transaction-processor` into `READ_ONLY_FENCED` mode (`settlement-engine` payouts suspended).
   ```bash
   kubectl --context paysecure-dr -n paysecure patch configmap feature-flags \
     --type merge -p '{"data":{"PARTITION_FENCE_MODE":"true","ALLOW_NEW_PAYOUTS":"false"}}'
   ```
9. **Step 9 (`7–9m` | `Network Engineer`):** Diagnose and remediate TGW Peering / Security Group / NACL / BGP route blackholes between `10.10.0.0/16` and `10.20.0.0/16`.
   ```bash
   aws ec2 search-transit-gateway-routes --region ap-south-1 \
     --transit-gateway-route-table-id tgw-rtb-0123456789 \
     --filters "Name=state,Values=blackhole"
   ```
10. **Step 10 (`9–11m` | `DBA on Rotation`):** Monitor Aurora `AuroraGlobalDBReplicationLag` once network link heals; if `settlement-engine` evening batch is running, throttle batch concurrency by 75% to let replication catch up `< 1s`.
    ```bash
    kubectl --context paysecure-prod -n paysecure set env deploy/settlement-engine BATCH_PACER_MS=250
    ```
11. **Step 11 (`11–13m` | `Data Engineer`):** Once replication heals, run **Cross-Region Idempotency & Dataset Merge Sweeper** comparing `(merchant_id, idempotency_key)` and `(rrn_utr)` across `ap-south-1` and `ap-south-2`.
    ```bash
    kubectl --context paysecure-prod -n paysecure exec deploy/reconciliation-worker -- \
      python3 /app/merge_partition_delta.py --window-minutes 15 --verify-npci
    ```
12. **Step 12 (`13–14m` | `Data Engineer`):** For any duplicate capture caused by cross-region client retries during an Active-Active partition, automatically issue an idempotent NPCI/Acquirer reversal (`status = AUTO_REVERSED_SPLIT_BRAIN`) and log adjustment in `merchant_escrow_ledger`.
13. **Step 13 (`14–15m` | `Primary On-Call SRE`):** Remove `/paysecure/dr/failover-suppressed` lock **only** after `AuroraGlobalDBReplicationLag < 500 ms` and `DynamoDB ReplicationLatency < 1,000 ms` for 3 consecutive minutes.
    ```bash
    aws ssm put-parameter --region ap-south-2 --name /paysecure/dr/failover-suppressed --value "false" --type String --overwrite
    ```

---

## 7. Communication Protocol

14. **Step 14 (`T+3m` | `Incident Commander`):** Internal Engineering Notification:
    > **Subject:** `[P1-Critical] Inter-Region Network Partition (ap-south-1 <-> ap-south-2) - Incident #{incident_id}.` **Status:** Mitigating. **Impact:** DR replication lagging; `ap-south-1` live payments 100% healthy; automated DR promotion suppressed to prevent split-brain. **IC:** `{name}`.
15. **Step 15 (`T+10m` | `Merchant Relations Lead`):** Merchant Communication (only if Active-Active fencing caused transient 503 retries):
    > **Subject:** `PaySecure Service Advisory - {date}.` Dear Merchant Partner, we temporarily consolidated traffic to our primary Mumbai region during an inter-region network event. All payment rails remain operational. Any retried transactions during `{window_IST}` are automatically deduplicated and reconciled before T+0 settlement.
16. **Step 16 (`Conditional` | `Compliance Head`):** Notify RBI if partition exceeded 30 minutes (degrading DR readiness below RPO=1m SLA) or if any split-brain duplicate settlements occurred.

---

## 8. Verification and Validation

17. **Step 17 (`DBA on Rotation`):** Confirm `AuroraGlobalDBReplicationLag < 500 ms`, `DynamoDB ReplicationLatency < 1,000 ms`, and `MSKReplicatorLagMessages < 1,000`.
18. **Step 18 (`Data Engineer`):** Verify `COUNT(*)` and `SUM(amount)` across `ap-south-1` and `ap-south-2` `transactions` tables have **zero discrepancy (`0` rows)**, and `https://api.paysecure.in/health/deep` passes.

---

## 9. Rollback Procedure

19. **Step 19 (`Network Engineer`):** If emergency TGW static route overrides introduced asymmetric routing, revert TGW route table entries to Git-managed Terraform state (`terraform apply -target=module.networking`).
20. **Step 20 (`Primary On-Call SRE`):** If `ap-south-2` was fenced and needs safe re-entry (Active-Active), ramp Route 53 weight `0% → 10% → 50%` over 10 minutes only after replication lag `== 0`.

---

## 10. Post-Incident Review

21. **Step 21 (`IC + Network`):** Reconstruct exact partition start/end timestamps, calculate max RPO exposure window, and run 5-Whys RCA with AWS Support.
22. **Step 22 (`SRE`):** Validate automated **Quorum Witness** logic (`Route 53 + S3 Witness`) behaved deterministically with zero false failover.
23. **Step 23 (`CRO`):** Quantify theoretical vs actual duplicate exposure and record reconciliation closure (`₹0` net loss).
24. **Step 24 (`Platform SRE`):** Schedule partition simulation test during next monthly DR drill.
25. **Step 25 (`Compliance Head`):** Archive partition evidence & reconciliation sign-off to S3 Object Lock.
