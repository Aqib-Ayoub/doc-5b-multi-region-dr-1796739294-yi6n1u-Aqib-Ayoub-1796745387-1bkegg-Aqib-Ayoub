# Failover Timing Diagram (`Total Real-World RTO = 195s / 3m 15s < 5m Mandate`)

> **Visualization:** Parallelized execution timeline proving why real-world failover completes in **3 minutes 15 seconds** (well inside the **4-minute internal SLO** and **5-minute NPCI/RBI ceiling**).

---

## 1. End-to-End Failover Gantt Timeline

```mermaid
gantt
    title PaySecure Multi-Region Failover Timeline (ap-south-1 -> ap-south-2) | Total RTO = 195s
    dateFormat X
    axisFormat %S s

    section Detection Phase (0-30s)
    Route 53 10s x 3 Health Check Failures      :crit, det1, 0, 30
    ap-south-2 Synthetic Probe Confirms Outage   :det2, 10, 30

    section Parallel Promotion (30-90s)
    Step Functions Orchestrator Triggered        :milestone, m1, 30, 0
    Aurora Global DB Detach + Promote Writer     :active, aur, 30, 90
    ElastiCache Secondary Promoted to Primary    :active, red, 30, 65
    MSK Replicator Pause + Producer Cutover      :active, msk, 30, 55
    EKS Warm Nodes Ready (6->24 Karpenter Burst) :active, eks, 30, 110

    section DNS & Client Cutover (90-195s)
    Route 53 Failover Flip to ap-south-2 ALB     :crit, dns, 85, 90
    30s DNS TTL + Global Edge Propagation        :prop, 90, 135
    SDK 2s Socket Timeout + Jittered Reconnect   :pool, 120, 170
    Full Steady State (1,200 TPS Headroom Ready) :done, steady, 170, 195
```

---

## 2. Phase-by-Phase Timing & SLA Justification

| Phase | Window | Duration | AWS SLA / Mechanism Basis | Critical Path? |
|---|---|---|---|---|
| **Phase 1: Detection** | `T+0s → T+30s` | `30s` | Route 53 fast interval (`10s × 3` failures) + `ap-south-2` probe | **Yes** |
| **Phase 2: DB & Cache Promotion** | `T+30s → T+90s` | `60s` | Aurora `remove-from-global-cluster` + `promote-read-cluster` (45–60s); Redis (`30s`) & MSK (`25s`) run in parallel | **Yes** |
| **Phase 3: DNS Flip & Propagation** | `T+85s → T+135s` | `50s` | Route 53 control-plane update (`< 5s`) + `30s` TTL + resolver refresh (`~45s`) | **Yes** |
| **Phase 4: Connection & Retry Stabilisation** | `T+135s → T+195s` | `60s` | SDK `2s` connect timeout, `15s` JVM DNS cache TTL, RDS Proxy warmup, DynamoDB idempotency deduplication | **Yes** |
| **Total End-to-End RTO** | **`T+0s → T+195s`** | **`3m 15s`** | **45s buffer under 4m internal SLO; 105s buffer under 5m NPCI/RBI limit** | **195s Total** |
