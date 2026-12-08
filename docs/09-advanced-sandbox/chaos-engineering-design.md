# Chaos Engineering Experiment Design (`docs/09-advanced-sandbox/`)

> **Sandbox Topic (+30 Bonus):** Production-Safe Chaos Engineering Specification for PaySecure Gateway covering **6+ multi-layer experiments** (Compute, Database, Cross-Region Network, DNS, Messaging, Secrets/Security) with strict blast radius controls and automated abort triggers.

---

## 1. Safety & Production Guardrails for Payment Infrastructure

Chaos experiments on a live `₹500 Crore/day` payment gateway require non-negotiable safety invariants:
1. **Low-Traffic Execution Window:** Initial runs strictly during Sunday `02:00–04:00 IST` (`~12–18 TPS`) before graduating to off-peak weekdays.
2. **Global Kill-Switch (`FIS_ABORT_ALL`):** Single SSM Parameter + AWS FIS Stop Condition wired directly to Prometheus alerts—terminating fault injection within `< 3 seconds` if any abort criterion trips.
3. **Zero Synthetic Contamination:** Chaos test flags tag synthetic transactions (`X-PaySecure-Chaos: true`) routed to dedicated test merchants (`M-CHAOS-001`) so real merchant balances are never touched.

---

## 2. Six-Experiment Specification Matrix

| ID | Target Layer | Fault Injection Mechanism | Steady-State Hypothesis | Blast Radius Control | Automated Abort Criteria | Primary Validation Metrics |
|---|---|---|---|---|---|---|
| **CE-01** | **EKS Compute** | Kill 1 random worker node (`aws ec2 terminate-instances` / AWS FIS) | Kubernetes reschedules evicted pods across surviving 2 AZs within `30s`; `PDB minAvailable=75%` prevents capacity drop; `0` failed tx | Single node only (`4.1%` fleet); non-CDE node group first; Sunday `02:30 IST` | `payment_api_error_rate > 0.1%` for `30s` OR pending pods `> 60s` | Pod reschedule time (`s`), 5xx count, HPA response latency |
| **CE-02** | **Aurora Database** | Inject `200 ms` latency on Aurora Writer via `tc qdisc netem` / FIS SSM on proxy | App timeouts (`connect=2s`, `query=150ms`) & Istio circuit breakers activate cleanly; `payment-api` P99 degrades gracefully without thread deadlock | Single DB proxy target / staged shadow pool; auto-revert `tc` timer `120s` | `transaction_p99_latency_ms > 500 ms` for `30s` OR RDS Proxy queue `> 200` | P99 latency (`ms`), circuit breaker state, DB connection pool depth |
| **CE-03** | **Cross-Region Net** | Drop replication packets (`iptables DROP` on Aurora/MSK peering test port in staging/canary) | `ap-south-2` Prometheus detects replication halt within `<= 60s`; `RB-05` failover-suppressor activates (`0` split-brain) | Scoped to replication port on canary replica / staging mirror; `5-min` hard TTL | `AuroraGlobalDBReplicationLag > 300,000 ms` (5m) | MTTD (`s`), PagerDuty trigger latency, suppressor SSM lock state |
| **CE-04** | **DNS / Route 53** | Override Route 53 health check status to `Disabled/Inverted` (`hc-mumbai-deep-api`) | Route 53 flips `api.paysecure.in` to `ap-south-2` ALB; SDKs reconnect cleanly within `<= 195s` RTO | Controlled health check override in Q1/Q2 GameDay; instant revert via `update-health-check` | Any client-visible `5xx` error `> 0.5%` beyond `120s` | DNS convergence time (`s`), total RTO (`s`), DynamoDB retry dedup count |
| **CE-05** | **MSK Kafka** | Inject 10 malformed/poison-pill Avro/JSON messages into `tx-events` topic | `webhook-dispatcher` & `settlement-engine` route invalid payloads to `tx-events-dlq` without crashing consumer pods; valid messages continue at `0` lag | Single topic (`tx-events`), strictly `10` synthetic poison-pill messages (`M-CHAOS-001`) | `kafka_consumer_group_lag > 100,000` msgs OR consumer pod `CrashLoopBackOff` | DLQ message count (`== 10`), consumer lag, valid event processing rate |
| **CE-06** | **Secrets / Security** | Temporarily revoke/expire one alternating DB credential version in Secrets Manager | Application connection pool (`RDS Proxy` + AWS SDK secret cache) detects auth error, forces Secrets Manager refresh, and retries seamlessly (`0` permanent failure) | Single alternating test credential (`AWSPENDING` user) for `60-second` window | `transaction_failure_rate > 1.0%` for `15s` | Auth refresh latency (`ms`), failed tx count (`== 0`), CloudTrail audit log |
| **CE-07** | **Microservice Mesh** *(Bonus)* | Inject `100% HTTP 503` on `fraud-detection` via Istio `FaultInjection` VirtualService | `transaction-processor` trips `40ms` circuit breaker in `< 5s` and switches to `FRAUD_STATIC_VELOCITY_ONLY` fallback (`RB-12`); success rate stays `>= 99.5%` | Scoped to `10%` shadow/canary header or Sunday low-traffic `60s` window | `payment_api_2xx_rate < 99.0%` for `20s` | Circuit breaker trip time (`s`), `payment-api` 2xx %, fallback audit count |

---

## 3. Continuous GameDay Execution Cadence
* **Monthly (`Month 1–10`):** Run `CE-01`, `CE-02`, `CE-05`, `CE-06` in staging weekly and in production low-traffic windows quarterly.
* **Annual Peak Validation (`Month 11`):** Run `CE-07` (`RB-12` cascading microservice failure) during live `45 TPS` traffic prior to `Month 12` full business-hours DR drill.
