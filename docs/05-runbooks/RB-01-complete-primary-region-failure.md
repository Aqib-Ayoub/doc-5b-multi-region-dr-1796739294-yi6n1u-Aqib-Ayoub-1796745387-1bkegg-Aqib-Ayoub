# RB-01: Complete Primary Region Failure (`ap-south-1` Mumbai Unreachable)

> **RTO Target:** `3m 15s (195s)` (< 5m regulatory ceiling) | **RPO Target:** `< 5s` (< 1m regulatory ceiling) | **Criticality:** P1-Critical (30 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-01` |
| **Scenario Name** | Complete Primary Region Failure (`ap-south-1` Mumbai) |
| **Category** | `infrastructure` |
| **Severity Classification** | `P1 - Critical` |
| **Affected Components** | All 12 EKS microservices, ALB/WAF (`ap-south-1`), Aurora Primary Writer (`paysecure-primary`), DynamoDB Mumbai replica, ElastiCache Primary, MSK Primary (6 brokers), Transit Gateway bank VPNs, Mumbai Prometheus/ELK |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold | Evaluation |
|---|---|---|---|---|
| **Route 53 (`us-east-1` global)** | `hc-paysecure-mumbai-composite` | `CALCULATED` (`min 2 of 3` children) | `hc-mumbai-deep-api` (`10s × 3`) + `SyntheticPaymentSuccess < 1` | `30s` |
| **CloudWatch (`ap-south-2`)** | `paysecure-mumbai-api-slo-breach` | `PaySecure/PaymentAPI` `SuccessRate2xxPercent` | `< 99.5%` for 2 consecutive 60s periods | `120s` |
| **CloudWatch (`ap-south-2`)** | `paysecure-aurora-repl-halt` | `AWS/RDS` `AuroraGlobalDBReplicationLag` / transfer bytes | `Bytes == 0` for 2 checks or lag `> 500ms` | `120s` |
| **Prometheus (`ap-south-2`)** | `MumbaiRegionBlackout` | `probe_success{job="mumbai-canary"}` from ≥ 2 probes | `== 0` for `30s` | `30s` |

---

## 3. Impact Assessment

* **Blocked Throughput:** `55.56 TPS` (16h business avg) to `1,200 TPS` (festival peak); `~3.2M tx/day` capacity at risk.
* **Financial Exposure:** **₹34.72 lakh/min GMV blocked** (`₹20.83 Cr/hr`); **₹62,500/min direct revenue loss** (`₹37.50 lakh/hr`); SLA penalty credits trigger after `52.6 min/yr` cumulative downtime.
* **Affected Merchants:** Up to **45,000 active merchants** (all payment rails: UPI, Cards, NetBanking, Wallets, BNPL).
* **Regulatory Exposure:** **RBI Master Direction** (6-hour mandatory incident notification + licence suspension risk if RTO > 4h); **NPCI UPI Technical Standards** (automated failover required `< 5 minutes`); **CERT-In** (mandatory reporting if cyber cause suspected).

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: Distinguishing Region Failure vs. Network Partition

```mermaid
flowchart TD
    A["Alert: hc-paysecure-mumbai-composite UNHEALTHY (T+30s)"] --> B{"Step 2: Do external probes (ap-southeast-1 & eu-west-1) reach ap-south-1 ALB?"}
    B -- "YES (only Hyd->Mum link down)" --> C["Branch 1: Inter-Region Network Partition -> Switch to RB-05"]
    B -- "NO (0/3 external regions reach Mum)" --> D{"Step 4: Is AWS Health / EC2 API in ap-south-1 responding?"}
    D -- "YES, only ALB/EKS failing" --> E["Branch 2: Partial Ingress/Compute Outage -> Scale ap-south-2 & Flip Route 53"]
    D -- "NO (Control plane dead/unreachable)" --> F{"Step 6: Check Aurora lag in ap-south-2 < 60s?"}
    F -- "YES (< 60s)" --> G["Branch 3: Standard Unplanned Detach+Promote in ap-south-2"]
    F -- "NO (> 60s lag)" --> H["Branch 4: Promote ap-south-2 + Flag T+0 Bank Recon Window"]
    G --> I{"Step 14: Managed failover-global-cluster completes < 15s?"}
    I -- "YES" --> J["Proceed to ElastiCache & EKS Cutover"]
    I -- "NO (Primary unreachable hangs)" --> K["Branch 5: Execute remove-from-global-cluster + promote-read-cluster"]
```

1. **Step 1 (`0–15s` | Automated / `Primary On-Call SRE`):** Acknowledge PagerDuty incident triggered by `ap-south-2` Alertmanager and verify Step Functions state machine `paysecure-dr-failover` execution started.
   ```bash
   aws stepfunctions list-executions --region ap-south-2 \
     --state-machine-arn arn:aws:states:ap-south-2:123456789012:stateMachine:paysecure-dr-failover \
     --status-filter RUNNING --max-results 5
   ```
2. **Step 2 (`15–35s` | `Primary On-Call SRE`):** Verify Route 53 multi-region health check observations to distinguish a true `ap-south-1` outage from an inter-region network partition (`RB-05`).
   ```bash
   aws route53 get-health-check-status --health-check-id hc-mumbai-deep-api \
     --query 'HealthCheckObservations[*].[Region,StatusReport.Status]' --output table
   ```
3. **Step 3 (`35–55s` | `Primary On-Call SRE`):** Verify `ap-south-2` EKS warm cluster and node readiness (`kubectl --context paysecure-dr`).
   ```bash
   aws eks update-kubeconfig --name paysecure-dr --region ap-south-2 --alias paysecure-dr
   kubectl --context paysecure-dr get nodes -o wide
   ```
4. **Step 4 (`55–75s` | `Incident Commander`):** Declare `P1-Critical Regional Disaster` in out-of-band War Room (Bridge `#inc-war-room` + Phone Tree) and verify AWS Health events for `ap-south-1`.
   ```bash
   aws health describe-events --region us-east-1 \
     --filter regions=ap-south-1,eventStatusCodes=open --output json
   ```
5. **Step 5 (`75–100s` | `DBA on Rotation`):** Capture last known replication lag in `ap-south-2` to bound the RPO reconciliation window before detaching/promoting Aurora.
   ```bash
   aws cloudwatch get-metric-statistics --region ap-south-2 --namespace AWS/RDS \
     --metric-name AuroraGlobalDBReplicationLag \
     --dimensions Name=DBClusterIdentifier,Value=paysecure-secondary \
     --start-time "$(date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%S)" \
     --end-time "$(date -u +%Y-%m-%dT%H:%M:%S)" --period 60 --statistics Maximum
   ```
6. **Step 6 (`100–120s` | `Primary On-Call SRE`):** Trigger immediate pre-emptive node & pod burst in `ap-south-2` from 6 warm nodes toward 24-node production capacity (if current TPS > 300).
   ```bash
   kubectl --context paysecure-dr -n paysecure scale deployment payment-api --replicas=18
   kubectl --context paysecure-dr -n paysecure scale deployment transaction-processor --replicas=18
   kubectl --context paysecure-dr -n paysecure-cde scale deployment tokenisation-service --replicas=8
   ```

---

## 5. Diagnostic Steps (2–5 Minutes — Parallel With Promotion)

7. **Step 7 (`120–135s` | `Primary On-Call SRE`):** Confirm `ap-south-1` API/ALB unreachability via curl from `ap-south-2` bastion/runner (`expect timeout/5xx`).
   ```bash
   curl -sk --max-time 3 -o /dev/null -w "%{http_code}\n" https://alb-mumbai.paysecure.in/health/deep
   ```
8. **Step 8 (`135–150s` | `DBA on Rotation`):** Inspect `paysecure-global` cluster membership and confirm `paysecure-secondary` in `ap-south-2` is currently a reader (`IsWriter=false`).
   ```bash
   aws rds describe-global-clusters --region ap-south-2 \
     --global-cluster-identifier paysecure-global \
     --query 'GlobalClusters[0].GlobalClusterMembers[*].[DBClusterArn,IsWriter]' --output table
   ```
9. **Step 9 (`150–165s` | `Data Engineer`):** Verify DynamoDB Global Table `paysecure-idempotency-sessions` is `ACTIVE` in `ap-south-2`.
   ```bash
   aws dynamodb describe-table --region ap-south-2 --table-name paysecure-idempotency-sessions \
     --query 'Table.{Status:TableStatus,Replicas:Replicas[*].[RegionName,ReplicaStatus]}' --output json
   ```
10. **Step 10 (`165–180s` | `Network Engineer`):** Confirm Transit Gateway BGP tunnels to NPCI UPI & acquiring banks are `UP` in `ap-south-2`.
    ```bash
    aws ec2 describe-vpn-connections --region ap-south-2 \
      --filters "Name=state,Values=available" \
      --query 'VpnConnections[*].[VpnConnectionId,VgwTelemetry[*].Status]' --output table
    ```
11. **Step 11 (`180–195s` | `Platform SRE`):** Check MSK Replicator state and consumer lag in `ap-south-2`.
    ```bash
    aws kafka list-replicators --region ap-south-2 \
      --query 'Replicators[?ReplicatorName==`paysecure-replicator`].[ReplicatorArn,ReplicatorState]' --output json
    ```
12. **Step 12 (`195–210s` | `Platform SRE`):** Check ElastiCache Global Datastore status in `ap-south-2`.
    ```bash
    aws elasticache describe-global-replication-groups --region ap-south-2 \
      --global-replication-group-id paysecure-global-redis \
      --query 'GlobalReplicationGroups[0].Members[*].[ReplicationGroupRegion,Role,Status]' --output table
    ```

---

## 6. Failover Execution Procedure (Critical Path Runs `T+30s → T+195s` / Verified Through `15m`)

> **Execution Note:** Steps 13–18 execute **in parallel** immediately after `T+30s` confirmation via Step Functions (or manually below if automation paused), delivering full traffic recovery within **`3m 15s (195s)`**. Steps 19–24 complete post-cutover scale-out and reconciliation.

13. **Step 13 (`30–90s` | `DBA on Rotation` | Critical Path):** Promote Aurora PostgreSQL `paysecure-secondary` in `ap-south-2` to standalone/primary writer. Try managed failover with 15s check; if primary unreachable, execute immediate detach + promote (`45–60s` total).
    ```bash
    # Attempt managed planned failover only if control plane healthy; otherwise detach & promote:
    aws rds remove-from-global-cluster --region ap-south-2 \
      --global-cluster-identifier paysecure-global \
      --db-cluster-identifier arn:aws:rds:ap-south-2:123456789012:cluster:paysecure-secondary

    aws rds promote-read-replica-db-cluster --region ap-south-2 \
      --db-cluster-identifier paysecure-secondary
    ```
    *Verification:* `aws rds describe-db-clusters --region ap-south-2 --db-cluster-identifier paysecure-secondary --query 'DBClusters[0].Status'` returns `available` and `ReaderEndpoint != Endpoint`.
14. **Step 14 (`30–65s` | `Platform SRE` | Parallel):** Promote ElastiCache Global Datastore secondary in `ap-south-2` to writable Primary.
    ```bash
    aws elasticache failover-global-replication-group --region ap-south-2 \
      --global-replication-group-id paysecure-global-redis \
      --primary-region ap-south-2 \
      --primary-replication-group-id paysecure-redis-dr
    ```
    *Verification:* `Role == PRIMARY` and `Status == available` in `describe-global-replication-groups`.
15. **Step 15 (`30–60s` | `Data Engineer` | Parallel):** Cut over Kafka producers to `ap-south-2` MSK cluster and update `region-config` ConfigMap (`KAFKA_BOOTSTRAP`, `AURORA_ENDPOINT`, `REDIS_ENDPOINT`).
    ```bash
    kubectl --context paysecure-dr -n paysecure patch configmap region-config \
      --type merge -p '{"data":{"active-region":"ap-south-2","aurora-endpoint":"paysecure-secondary.cluster-xxxx.ap-south-2.rds.amazonaws.com"}}'
    kubectl --context paysecure-dr -n paysecure rollout restart deployment/transaction-processor deployment/settlement-engine deployment/webhook-dispatcher
    ```
16. **Step 16 (`60–90s` | `Network Engineer` | Critical Path):** Confirm Route 53 automated failover flipped `api.paysecure.in` to `ap-south-2` ALB; if `hc-paysecure-mumbai-composite` has not yet transitioned, force manual DNS UPSERT (`< 5s`).
    ```bash
    aws route53 change-resource-record-sets --hosted-zone-id Z0123456789PAYSECURE \
      --change-batch '{"Changes":[{"Action":"UPSERT","ResourceRecordSet":{"Name":"api.paysecure.in.","Type":"A","AliasTarget":{"HostedZoneId":"Z0172839485HYD","DNSName":"dualstack.paysecure-dr-alb-hyderabad-445566.ap-south-2.elb.amazonaws.com.","EvaluateTargetHealth":true}}}]}'
    ```
    *Verification:* `dig +short api.paysecure.in @8.8.8.8` resolves to `ap-south-2` ALB IPs within `30–45s`.
17. **Step 17 (`90–135s` | `Primary On-Call SRE`):** Activate RDS Proxy target verification and verify zero DB connection pool errors across `payment-api` and `transaction-processor` pods.
    ```bash
    aws rds describe-db-proxy-targets --region ap-south-2 --db-proxy-name paysecure-dr-proxy \
      --query 'Targets[*].[RdsResourceId,TargetHealth.State]' --output table
    ```
18. **Step 18 (`135–195s` | `Primary On-Call SRE`):** Confirm `payment-api`, `transaction-processor`, and `tokenisation-service` `/health/ready` endpoints return HTTP `200` and live merchant TPS stabilizes on `ap-south-2`.
    ```bash
    for svc in payment-api transaction-processor settlement-engine; do
      kubectl --context paysecure-dr -n paysecure exec deploy/$svc -- curl -sf http://localhost:8080/health/ready
    done
    ```
19. **Step 19 (`3–6m` | `DBA on Rotation`):** Add a secondary Aurora reader instance in `ap-south-2b` (`db.r6g.2xlarge`) so `merchant-portal` and `reconciliation-worker` offload reads from the new writer.
    ```bash
    aws rds create-db-instance --region ap-south-2 \
      --db-instance-identifier paysecure-secondary-reader-1 \
      --db-cluster-identifier paysecure-secondary \
      --db-instance-class db.r6g.2xlarge --engine aurora-postgresql
    ```
20. **Step 20 (`5–10m` | `Data Engineer`):** Execute NPCI `ReqChkTxn` & Acquirer Status Sweeper for all DynamoDB records left in `DISPATCHED_TO_RAIL` during the final 10 seconds before Mumbai died.
    ```bash
    kubectl --context paysecure-dr -n paysecure create job --from=cronjob/in-flight-reconciler manual-failover-recon-$(date +%s)
    ```
21. **Step 21 (`10–12m` | `Platform SRE`):** Scale MSK DR cluster from 3 → 6 brokers (or verify auto-scaling) if peak traffic approaches 1,200 TPS (`50,000 msg/s`).
    ```bash
    aws kafka update-broker-count --region ap-south-2 \
      --cluster-arn arn:aws:kafka:ap-south-2:123456789012:cluster/paysecure-dr/uuid \
      --current-version K123456 --target-number-of-broker-nodes 6
    ```

---

## 7. Communication Protocol

22. **Step 22 (`T+2m` | `Incident Commander`):** Send Internal Engineering Notification:
    > **Subject:** `[P1-Critical] Complete Primary Region Failure (ap-south-1) - Incident #{incident_id}.`
    > **Status:** Mitigating (DR Failover to `ap-south-2` in progress). **Impact:** Mumbai `ap-south-1` unreachable (`1,200` peak / `55.56` avg TPS, `₹62,500/min` rev). **Affected Components:** All 12 services in `ap-south-1`. **Current Actions:** Step Functions promoting Aurora, Redis, MSK & Route 53 in `ap-south-2`. **ETA:** `3m 15s` RTO. **Incident Commander:** `{name}`. **War Room:** `{bridge_url} / {phone}`.
23. **Step 23 (`T+4m` | `Merchant Relations Lead`):** Send Merchant Service Advisory to 45,000 merchants & update `status.paysecure.in`:
    > **Subject:** `PaySecure Service Advisory - {date}.`
    > Dear Merchant Partner, we experienced a regional cloud disruption in Mumbai at `{time_IST}` impacting payment APIs for ~3 minutes. **Payment methods affected:** Brief interruption across all rails (`< 4 min`). **Payment methods operational:** All rails (UPI, Cards, NetBanking, Wallets, BNPL) are now processing via our Hyderabad DR region. Updates every `15 minutes`. Urgent queries: `+91-22-XXXX-XXXX`.
24. **Step 24 (`T+15m` / Within 6 Hours | `CISO & Compliance Head`):** Dispatch Mandatory Regulatory Notification to **RBI (DPSS)**, **NPCI**, and **CERT-In**:
    > **To:** Reserve Bank of India (DPSS) / NPCI / CERT-In. **From:** PaySecure Gateway Private Limited (PPA Licence: `{number}`). **Subject:** Mandatory Incident Report - `{date}`. **Classification:** P1-Critical. **Time of Detection:** `{timestamp_IST}`. **Nature:** Complete AWS `ap-south-1` infrastructure failure; automated failover executed to `ap-south-2` (Hyderabad, India-only). **Impact:** `{duration_min}` min outage; `{tx_affected}` in-flight tx reconciled via `ReqChkTxn`. **Data Residency:** 100% India-resident (`ap-south-2`). **Contact:** `{CISO_name}, {phone}, {email}`.

---

## 8. Verification and Validation

25. **Step 25 (`T+4m` | `Primary On-Call SRE`):** Verify external HTTPS synthetic payment (`₹1` UPI + tokenized Card) succeeds end-to-end against `https://api.paysecure.in/health/deep` and returns `200 OK` with P99 `< 220 ms`.
    ```bash
    python3 scripts/health-checks/synthetic_tx_probe.py --endpoint https://api.paysecure.in --region ap-south-2 --verify-aurora
    ```
26. **Step 26 (`T+5m` | `Incident Commander`):** Confirm **DR Readiness Dashboard** and **Incident Response Dashboard** in `ap-south-2` Grafana show `SuccessRate >= 99.8%`, zero 5xx spikes, and active webhook/settlement Kafka consumption.

---

## 9. Rollback Procedure (If `ap-south-2` Failover Fails or Causes Instability)

27. **Step 27 (`DBA / SRE`):** Check if `ap-south-1` has recovered (`hc-mumbai-deep-api` healthy across 3 regions). Never bounce traffic back to a dead region; if `ap-south-2` exhibits configuration drift (`FMEA-01`), roll back the `region-config` ConfigMap or Helm release in `ap-south-2` (`kubectl --context paysecure-dr -n paysecure rollout undo deployment/transaction-processor`, `~45s`).
28. **Step 28 (`Incident Commander`):** If *both* `ap-south-1` and `ap-south-2` are simultaneously degraded, flip `status.paysecure.in` to the Singapore CloudFront static advisory (`scripts/failover/route53_failover.sh --status-only-sgp`, `~30s`) while returning `HTTP 503 Retry-After: 30` on payment ingress (zero CHD ever sent to Singapore).

---

## 10. Post-Incident Review (PIR)

29. **Step 29 (`T+24h` | `Incident Commander`):** Reconstruct exact second-by-second timeline (detection → promotion → DNS convergence → reconciliation closure) and execute **5-Whys Root Cause Analysis** on any step exceeding its SLA budget.
30. **Step 30 (`T+72h` | `Compliance Head`):** Complete Regulatory Notification & Audit Closure Checklist: (a) RBI & NPCI final RCA submission, (b) T+0 bank/NPCI settlement checksum sign-off (`0` INR variance), (c) rebuild `ap-south-1` as secondary reader and schedule Sunday 03:00 IST planned switchback (`docs/09-advanced-sandbox/zero-downtime-region-migration.md`), (d) archive CloudTrail + VPC Flow Logs proving India-only residency to S3 Object Lock.
