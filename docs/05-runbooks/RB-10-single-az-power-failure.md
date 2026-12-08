# RB-10: Data Centre Power Failure (Single Availability Zone `ap-south-1a`)

> **RTO Target:** `< 60s` automatic intra-region recovery (cross-region failover only if multi-AZ cascades) | **RPO Target:** `0` | **Criticality:** P2-Medium (18 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-10` |
| **Scenario Name** | Single Availability Zone Power Failure (`ap-south-1a` Outage) |
| **Category** | `infrastructure` |
| **Severity Classification** | `P2 - Medium` (escalates to `P1` if capacity drops below peak demand or second AZ degrades) |
| **Affected Components** | ~33% of EKS worker nodes (`8 of 24` nodes), Aurora Primary Writer (`db.r6g.2xlarge` in `1a`), 2 of 6 MSK Kafka brokers, 1 ElastiCache shard AZ, `1a` NAT Gateway |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **Prometheus (`ap-south-1` & `2`)** | `EKSNodesUnreadySpike` | `count(kube_node_status_condition{condition="Ready",status="false"})` | `> 2 nodes` for `3m` (`P2`) |
| **CloudWatch (`ap-south-1`)** | `AuroraPrimaryFailoverEvent` | RDS Event `RDS-EVENT-0049` (Multi-AZ automatic failover) | `>= 1` event |
| **CloudWatch (`ap-south-1`)** | `MSKUnderReplicatedPartitions` | `AWS/Kafka` `UnderReplicatedPartitions` | `> 0` for `2m` |

---

## 3. Impact Assessment

* **Capacity Impact:** Immediate loss of **33% compute capacity** (8 EKS nodes), **1 Aurora writer** (auto-fails over to `1b` reader in `30–60s` with `RPO = 0`), and **2 of 6 MSK brokers** (`min.insync.replicas = 2`, replication factor `= 3` → **zero topic outage**).
* **Revenue & Traffic Impact:** Brief `30–60s` Aurora write pause during Multi-AZ promotion (`~₹1.5–₹3L` transient retry delay, absorbed by RDS Proxy + SDK retries). Surviving 2 AZs (`1b` + `1c`, 16 nodes) easily serve `55.56 TPS` normal load; **festival peak `1,200 TPS` requires rapid Karpenter/ASG expansion in `1b/1c`**.
* **Regulatory Exposure:** None unless outage cascades across multiple AZs and breaches 5-minute RTO.

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: Single-AZ Auto-Heal vs. Cross-Region Failover Trigger

```mermaid
flowchart TD
    A["Alert: >2 EKS Nodes Unready in ap-south-1a + Aurora Failover"] --> B{"Step 2: Are ap-south-1b and ap-south-1c 100% healthy?"}
    B -- "NO (>= 2 AZs degraded)" --> C["Branch 1: Cascading Multi-AZ Failure -> Trigger RB-01 Cross-Region Failover"]
    B -- "YES (1b & 1c Healthy)" --> D["Step 3: Verify Aurora Multi-AZ Reader in 1b Promoted (< 60s)"]
    D --> E{"Step 5: Is current traffic > 700 TPS (exceeding 16 remaining nodes)?"}
    E -- "YES (Festival Peak)" --> F["Branch 2: Karpenter Immediate Scale-Out +8 Nodes in 1b/1c"]
    E -- "NO (Normal Load < 700 TPS)" --> G["Branch 3: Drain 1a Nodes & Reschedule Pods onto 1b/1c"]
    F --> H{"Step 8: Is Payment API 2xx >= 99.5% & P99 < 250ms?"}
    H -- "YES" --> I["Stay in ap-south-1; Rebuild 1a Capacity When AWS Recovers"]
    H -- "NO (Sustained > 3m SLO breach)" --> J["Branch 4: Execute RB-01 Failover to ap-south-2"]
```

1. **Step 1 (`0–30s` | `Primary On-Call SRE`):** Confirm scope is strictly `ap-south-1a` (`aws health describe-events --region ap-south-1`) and verify `1b`/`1c` remain healthy.
   ```bash
   kubectl --context paysecure-prod get nodes -L topology.kubernetes.io/zone --sort-by='.metadata.labels.topology\.kubernetes\.io/zone'
   ```
2. **Step 2 (`30–60s` | `DBA on Rotation`):** Monitor Aurora Multi-AZ automatic failover from `1a` writer to `1b` reader replica (`30–60s` SLA, `RPO = 0` via 3-AZ storage quorum).
   ```bash
   aws rds describe-db-clusters --region ap-south-1 --db-cluster-identifier paysecure-primary \
     --query 'DBClusters[0].DBClusterMembers[*].[DBInstanceIdentifier,IsClusterWriter,PromotionTier]' --output table
   ```
3. **Step 3 (`60–90s` | `Primary On-Call SRE`):** Cordon dead `ap-south-1a` EKS nodes (`NotReady`) so Kubernetes immediately reschedules evicted pods strictly into `ap-south-1b` and `ap-south-1c` without scheduling timeouts.
   ```bash
   for node in $(kubectl --context paysecure-prod get nodes -l topology.kubernetes.io/zone=ap-south-1a -o name); do
     kubectl --context paysecure-prod cordon "$node"
   done
   ```
4. **Step 4 (`90–120s` | `Network Engineer`):** Confirm ALB and NAT Gateway traffic automatically shifts out of `ap-south-1a` to `1b`/`1c` targets (`Cross-Zone Load Balancing` active).

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `Primary On-Call SRE`):** Assess remaining pod capacity vs current TPS (`16` healthy nodes in `1b/1c` support up to `~800 TPS`; trigger Karpenter burst if TPS > 700 or CPU > 65%).
   ```bash
   kubectl --context paysecure-prod top nodes
   kubectl --context paysecure-prod -n paysecure get pods -o wide | grep -E "Pending|Terminating|Crash"
   ```
6. **Step 6 (`3–4m` | `Data Engineer`):** Verify MSK Kafka (`4 of 6` brokers in `1b/1c`) elected new partition leaders cleanly with `OfflinePartitionsCount == 0`.
   ```bash
   aws cloudwatch get-metric-statistics --region ap-south-1 --namespace AWS/Kafka \
     --metric-name OfflinePartitionsCount --dimensions "Name=Cluster Name,Value=paysecure-primary" \
     --start-time "$(date -u -d '5 minutes ago' +%Y-%m-%dT%H:%M:%S)" --end-time "$(date -u +%Y-%m-%dT%H:%M:%S)" --period 60 --statistics Maximum
   ```
7. **Step 7 (`4–5m` | `Primary On-Call SRE`):** Check RDS Proxy target health and verify `AuroraGlobalDBReplicationLag` to `ap-south-2` remained `< 1s` across the intra-region writer swap.

---

## 6. Capacity Restoration & Failover Decision Framework (5–15 Minutes)

8. **Step 8 (`5–7m` | `Primary On-Call SRE` | Cross-Region Decision Gate):** Evaluate **3-Minute Cross-Region Failover Rule**:
   * **Stay in `ap-south-1`** if `SuccessRate2xx >= 99.5%`, `P99 < 250 ms`, and `OfflinePartitionsCount == 0`.
   * **Fail over to `ap-south-2` (`RB-01`)** immediately if `1b` or `1c` shows correlated power/network degradation OR `SuccessRate2xx < 99.5%` persists beyond `T+4m`.
9. **Step 9 (`7–10m` | `Primary On-Call SRE`):** Scale EKS Auto Scaling Group / Karpenter capacity in `ap-south-1b` and `ap-south-1c` (`+8` replacement nodes so total cluster returns to `24` healthy nodes across 2 AZs).
   ```bash
   aws autoscaling update-auto-scaling-group --region ap-south-1 \
     --auto-scaling-group-name paysecure-eks-1b-1c-ng --desired-capacity 24 --max-size 36
   ```
10. **Step 10 (`10–12m` | `DBA on Rotation`):** Verify Aurora `1b` writer has one healthy reader in `1c`; if `1a` outage exceeds 30 minutes, temporarily launch a second reader in `1c` (`paysecure-primary-temp-reader`) to maintain 2-AZ read redundancy.
11. **Step 11 (`12–15m` | `Primary On-Call SRE`):** Verify ElastiCache Redis automatically promoted `1b/1c` replica shards (`0` cache cluster outage).

---

## 7. Communication Protocol

12. **Step 12 (`T+4m` | `Incident Commander`):** Internal Engineering Notification:
    > **Subject:** `[P2-Medium] Single AZ Power Loss (ap-south-1a) - Incident #{incident_id}.` **Status:** Mitigated (Auto-Recovered in `1b/1c`). **Impact:** Brief 45s Aurora Multi-AZ failover; 8 `1a` nodes cordoned and capacity added in `1b/1c`. Live payments 100% healthy. **IC:** `{name}`.
13. **Step 13 (`Conditional` | `Merchant Relations`):** No merchant advisory required if `SuccessRate >= 99.5%` and recovery `< 60s`; notify only if prolonged peak degradation occurs.

---

## 8. Verification and Validation

14. **Step 14 (`Primary On-Call SRE`):** Verify all 12 microservices report `READY` pods across `1b/1c`, `PDB` compliance is 100%, and `https://api.paysecure.in/health/deep` passes (`P99 <= 190 ms`).
15. **Step 15 (`Data Engineer`):** Confirm MSK `UnderReplicatedPartitions` clears once `1a` brokers return (or temporarily adjust ISR if outage > 2h).

---

## 9. Rollback Procedure

16. **Step 16 (`Primary On-Call SRE`):** Once AWS restores `ap-south-1a` power, uncordon `1a` nodes gradually (`kubectl uncordon`), rebalance EKS/Aurora/MSK across all 3 AZs (`1a/1b/1c`), and remove the temporary extra `1c` Aurora reader.

---

## 10. Post-Incident Review

17. **Step 17 (`SRE + DBA`):** Verify Aurora Multi-AZ failover time (`< 60s`) and `PodDisruptionBudget` (`minAvailable: 75%`) behavior during sudden 33% node loss.
18. **Step 18 (`Platform SRE`):** Log drill/real-world metrics against Month 1 & Month 5 DR benchmarks and update capacity headroom alerts.
