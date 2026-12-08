# Automated Failover Decision Engine (`docs/09-advanced-sandbox/`)

> **Sandbox Topic (+30 Bonus):** Multi-Signal Weighted Failover Decision Engine eliminating false-positive failovers, preventing split-brain during network partitions, avoiding failover during CI/CD rollouts or flap loops, and enforcing deterministic Step Functions orchestration.

---

## 1. Why Simple Health Checks Are Dangerous

A single HTTP health-check failure cannot distinguish between: (a) a genuine regional outage (`RB-01`), (b) an inter-region network partition (`RB-05`), (c) a bad application rollout affecting both regions (`RB-12`), or (d) an external NPCI UPI outage (`RB-08`). Triggering failover blindly in cases (b), (c), or (d) either causes **split-brain**, **double-outage**, or **unnecessary 3-minute disruption**.

---

## 2. Multi-Signal Weighted Scoring Model (`FailoverScore` ∈ `[0, 100]`)

The Decision Engine runs inside **`ap-south-2` (Hyderabad)** every **10 seconds** as an AWS Lambda + Step Functions state machine, consuming 6 independent signals:

| Signal ID | Signal Name | Source | Weight ($w_i$) | Raw Condition for $s_i = 1.0$ (Full Failure) | Partial / Degraded ($s_i = 0.5$) | Anti-False-Positive Role |
|---|---|---|---|---|---|---|
| **$S_1$** | **Multi-Region External HTTP Probe** | Route 53 (`>= 3` global checkers) | **30** | `0/3` external regions reach Mumbai `/health/deep` | `1/3` reachable | Distinguishes regional blackout from Hyd↔Mum link cut (`RB-05`) |
| **$S_2$** | **Synthetic End-to-End Tx Probe** | `ap-south-2` Canary Runner | **25** | `3` consecutive synthetic ₹1 tx fail (`30s`) | `2` consecutive failures | Detects silent DB/Kafka deadlock behind healthy ALB |
| **$S_3$** | **Payment API 2xx SLO** | CloudWatch (`ap-south-2` cross-acct) | **20** | `SuccessRate2xx < 95%` for `2m` | `95% <= Rate < 99.5%` | Quantifies live merchant impact (`RB-12` vs minor blip) |
| **$S_4$** | **Aurora / Control Plane Reachability** | AWS RDS & EC2 API (`ap-south-1`) | **15** | Control-plane API timeout / `AuroraPrimaryUnavailable` | Elevated API latency `> 3s` | Confirms infrastructure-level failure vs app bug |
| **$S_5$** | **Cards Rail Sanity Check** | `ap-south-2` / `ap-south-1` Rail Probe | **10** | Both UPI & Cards failing simultaneously inside Mumbai | Only 1 rail failing (`UPI`) | Prevents failover during external NPCI UPI outage (`RB-08`) |
| **Penalty** | **Safety Veto Modifiers** | SSM / ArgoCD / History | **-100 (Veto)** | Active `failover-suppressed` OR `deploy_in_progress < 5m` OR `failovers_last_60m >= 1` | Lag `> 60s` (forces **Manual IC Approval**) | Prevents split-brain, rollout confusion, and failover flapping |

### Score Formula & Decision Thresholds
$$\text{FailoverScore} = \left(\sum_{i=1}^{5} w_i \cdot s_i\right) - \text{VetoPenalties}$$

| Computed Score | State Transition | Automated Action |
|---|---|---|
| **0 – 39** | `HEALTHY / OBSERVE` | Normal `ap-south-1` operation; log telemetry only. |
| **40 – 69** | `DEGRADED_PREWARN` | Page `Primary On-Call SRE` (`P2`), pre-warm `ap-south-2` EKS nodes (`6 → 12`), pause non-critical deploys. |
| **70 – 84** | `FAILOVER_CANDIDATE (HUMAN GATE)` | Page `Incident Commander` (`P1`) with 1-click **Slack/PagerDuty Approve** button (`30s` SLA); auto-check RPO lag. |
| **85 – 100** | `AUTO_FAILOVER_TRIGGERED` | Immediate parallel `ap-south-2` promotion (`RB-01` Steps 13–18) — **zero human wait** (`<= 3m 15s` RTO). |
| **Any + Veto** | `SUPPRESSED_MANUAL_ONLY` | Blocks auto-failover; alerts IC why suppressed (e.g., *"Partition detected — Mumbai reachable from Singapore & EU"* or *"Anti-flap cooldown active"*). |

---

## 3. Decision Engine State Machine Diagram

```mermaid
stateDiagram-v2
    [*] --> HEALTHY
    HEALTHY --> DEGRADED_PREWARN : Score 40-69 (2 consecutive 10s ticks)
    DEGRADED_PREWARN --> HEALTHY : Score < 30 for 3 minutes
    DEGRADED_PREWARN --> FAILOVER_CANDIDATE : Score 70-84
    DEGRADED_PREWARN --> AUTO_FAILOVER : Score >= 85 AND No Veto
    FAILOVER_CANDIDATE --> AUTO_FAILOVER : IC Approves OR Score >= 85
    FAILOVER_CANDIDATE --> SUPPRESSED_MANUAL : Partition / Flap Veto Active
    AUTO_FAILOVER --> PROMOTING_DR : Parallel Aurora + Redis + MSK + Route53
    PROMOTING_DR --> DR_ACTIVE_COOLDOWN : Steady State Verified (Lock 60m Anti-Flap)
    SUPPRESSED_MANUAL --> DR_ACTIVE_COOLDOWN : IC Force-Override (Hardware MFA)
```

---

## 4. Override Mechanisms & Anti-Flapping Controls
* **Anti-Flap Cooldown (`60 minutes`):** Once `DR_ACTIVE_COOLDOWN` is entered, automated failback is **strictly locked for 60 minutes**—preventing DNS oscillation if `ap-south-1` recovers intermittently.
* **IC Break-Glass Override:** The Incident Commander can force or abort failover at any time via MFA-protected SSM parameter `/paysecure/dr/manual-override` (`FORCE_PROMOTE` | `FORCE_ABORT`).
* **Deployment Lockout Guard:** ArgoCD sets `/paysecure/dr/active-rollout = true` for `5 minutes` during releases; if `S3` drops during that window, the engine triggers **instant ArgoCD rollback first** before considering region failover.
