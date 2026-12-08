# Cost Optimisation Deep-Dive (`docs/09-advanced-sandbox/`)

> **Sandbox Topic (+20 Bonus):** Detailed FinOps engineering analysis evaluating **AWS Compute Savings Plans vs. EC2/RDS Reserved Instances**, **Spot Instances for non-critical payment workloads**, and **Right-Sizing Evidence**—bridging PaySecure from `1.70x` (`₹13.60 Cr/yr`) down to **`1.39x` (`₹11.12 Cr/yr`)** inside the Board's `1.40x` budget ceiling.

---

## 1. Savings Plans vs. Reserved Instances (RI) Commitment Strategy

| Commitment Instrument | Workload Target | Term & Payment | Discount Achieved | Flexibility | Monthly Savings (INR L) |
|---|---|---|---|---|---|
| **AWS Compute Savings Plans (1-Yr)** | Steady-state EKS worker nodes (`24` Mumbai + `6` Hyderabad warm nodes = `30` nodes) | 1-Year, No/Partial Upfront | **~28–31%** vs On-Demand | High: applies across instance families (`m6i` ↔ `c6i` ↔ `r6i`) and **across `ap-south-1` & `ap-south-2`** automatically! | **₹4.35 L / mo** |
| **Amazon RDS Reserved Instances (1-Yr)** | Aurora `db.r6g.2xlarge` (`1` Mumbai writer + `2` Mumbai readers + `1` Hyderabad standby = `4` instances) | 1-Year, Partial Upfront | **~32%** vs On-Demand | Medium: region-locked (`3` in `ap-south-1`, `1` in `ap-south-2`), size-flexible within `r6g` family | **₹2.15 L / mo** |
| **ElastiCache Reserved Nodes (1-Yr)** | 3-shard primary (`ap-south-1`) + 3-shard replica (`ap-south-2`) | 1-Year, Partial Upfront | **~27%** vs On-Demand | Region-locked; justified by constant 24x7 caching footprint | **₹1.10 L / mo** |

* **Why Compute Savings Plans Beat EC2 Standard RIs for DR:** During a region failover, EKS scales down in `ap-south-1` and bursts in `ap-south-2`. Compute Savings Plans **follow compute usage automatically across regions** without manual RI modification or wasted regional commitments.

---

## 2. Spot Instance Evaluation for Non-Critical / Fault-Tolerant Workloads

PaySecure strictly **prohibits** Spot instances in the synchronous payment path (`payment-api`, `transaction-processor`, `tokenisation-service`, `fraud-detection`, `rate-limiter`) or stateful nodes (Aurora/Redis/MSK). However, **4 asynchronous/batch microservices** (~30% of EKS pods) are ideal Spot candidates:

| Microservice | Spot Safe? | Interruption Tolerance | Fallback / Queue Buffer | Cost Saving |
|---|---|---|---|---|
| `notification-service` | **Yes (100% Spot)** | High (`<= 2m` SQS/MSK retry) | MSK 7-day buffer + 2-min AWS Spot interruption drain | **~65% node savings** |
| `audit-logger` | **Yes (75% Spot + 25% On-Demand)** | High (`consumer offset` checkpointed) | Re-consumed automatically by surviving On-Demand pod | **~50% node savings** |
| `reconciliation-worker` | **Yes (100% Spot)** | High (idempotent T+0 batch jobs) | Re-queued via Kubernetes Job backoffLimit | **~65% node savings** |
| `webhook-dispatcher` | **Hybrid (50% On-Demand / 50% Spot)** | Medium (delivery SLAs) | On-Demand baseline handles 55.56 TPS; Spot handles burst | **~35% burst savings** |

---

## 3. Infrastructure Right-Sizing Evidence (`cost-model.xlsx` Bridge)

| Component | Unoptimised Sizing (`1.70x`) | Right-Sized Spec (`1.39x`) | Quantitative Evidence Supporting Right-Sizing |
|---|---|---|---|
| **EKS DR Nodes (`ap-south-2`)** | 24 idle `m6i.xlarge` (`180` pods 24x7) | **6 warm nodes** + Karpenter burst (`45–90s`) | `55.56 TPS` avg requires only `4` `payment-api` pods (`HPA averageValue: 200 TPS/pod`); 6 nodes give **7x baseline headroom** immediately while cutting 18 idle standby nodes (`-₹7.70L/mo`). |
| **Aurora DR Standby** | `1` Writer-standby + `2` idle Readers (`3 × r6g.2xl`) | **1× `db.r6g.2xlarge`** standby + StepFn auto-reader at `T+4m` | Storage layer is 100% 3-AZ replicated regardless of compute count; 1 standby instance handles `55–400 TPS` immediately (`-₹2.83L/mo`). |
| **MSK DR Brokers** | 6 idle `kafka.m5.xlarge` brokers (`ap-south-2`) | **3 brokers** (`1/AZ`) auto-scalable to 6 | `55.56 TPS` avg ≈ `~2,500 msg/s` (3 brokers sustain `> 30,000 msg/s`); scales to 6 only on regional failover (`-₹1.14L/mo`). |
| **AWS Shield Advanced** | Budgeted `$3,000 × 2` regions = `$6,000/mo` | **Single account `$3,000/mo`** covering both ALBs | AWS Shield Advanced subscription is per-AWS-Account, not per-region (`-₹2.50L/mo` accounting correction). |
