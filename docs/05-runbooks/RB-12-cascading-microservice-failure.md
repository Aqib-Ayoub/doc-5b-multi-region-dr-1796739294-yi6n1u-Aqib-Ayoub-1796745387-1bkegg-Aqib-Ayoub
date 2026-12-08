# RB-12: Cascading Microservice Failure (`fraud-detection` Failure Loop)

> **RTO Target:** `< 3m` circuit-breaker isolation & rollback (< 5m ceiling) | **RPO:** `0` | **Criticality:** P1-Critical / High (22 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-12` |
| **Scenario Name** | Cascading Microservice Failure (`fraud-detection` Loop Drops Success Rate 99.8% → 42%) |
| **Category** | `application` |
| **Severity Classification** | `P1 - Critical` (58% transaction failure rate) |
| **Affected Components** | `fraud-detection`, `transaction-processor`, `payment-api`, Istio service mesh, Aurora read connections |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **Prometheus (`paysecure`)** | `PaymentAPISuccessRateCritical` | `sum(rate(http_requests_total{app="payment-api",status=~"2.."}[2m])) / sum(rate(http_requests_total{app="payment-api"}[2m]))` | `< 99.5%` for `2m` (`P1`) |
| **Prometheus (`paysecure`)** | `FraudDetectionLatencyTimeout` | `histogram_quantile(0.99, fraud_detection_duration_ms)` | `> 300 ms` or error rate `> 5%` for `60s` |
| **CloudWatch (`ap-south-2`)** | `hc-mumbai-api-slo` | `PaySecure/PaymentAPI` `SuccessRate2xxPercent < 99.5%` | `2` periods (`120s`) |

---

## 3. Impact Assessment

* **Symptom:** `fraud-detection` enters a memory/CPU crash-loop or slow-query stall (`> 2,000 ms`), causing `transaction-processor` gRPC worker threads to pile up waiting—cascading into `payment-api` 504 timeouts (**success rate plunges from 99.8% to 42%**).
* **Revenue Exposure:** At 58% failure rate (`32 TPS` avg / `696 TPS` peak failed), losing **`₹36,250/min` (`₹21.75L/hr`)** at average load or up to **₹20.1L/min GMV** at peak.
* **Critical Anti-Pattern Warning:** Because the bug is in the **application container** (deployed identically to `ap-south-2`!), **failing over to Hyderabad will NOT fix a bad `fraud-detection` release**—it would only replicate the 42% failure rate to DR! Remediation must **shed/bypass `fraud-detection` via circuit breaker and roll back the bad deployment**.

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: Isolating Cascading Failure vs. Region Failover

```mermaid
flowchart TD
    A["Alert: PaymentAPI Success Rate < 99.5% (Dropping Toward 42%)"] --> B{"Step 2: Is failure isolated to 1 microservice (fraud-detection) in Jaeger/Istio?"}
    B -- "NO (All services failing DB/Net)" --> C["Branch 1: Infrastructure Failure -> Check Aurora/RB-01/RB-10"]
    B -- "YES (fraud-detection gRPC timeouts)" --> D["Step 3: Activate Istio Circuit Breaker + Hard 40ms Timeout"]
    D --> E{"Step 5: Did a deployment occur within the last 60 minutes?"}
    E -- "YES (Bad Release)" --> F["Branch 2: Immediate Rollout Undo + Temporary Rule-Fallback Bypass"]
    E -- "NO (Data/Traffic Triggered Bug)" --> G["Branch 3: Enable Degraded Static Fraud Rules (`BYPASS_ML_SCORING=true`)"]
    F --> H{"Step 9: Does PaymentAPI 2xx recover >= 99.5% within 2m?"}
    G --> H
    H -- "YES" --> I["Monitor Elevated Risk Rules + Perform Post-Incident Circuit Breaker Tuning"]
    H -- "NO" --> J["Branch 4: Shed Non-Essential APIs & Escalate to Lead App Engineer"]
```

1. **Step 1 (`0–30s` | `Primary On-Call SRE`):** **Suppress automatic Route 53 cross-region failover** if `hc-mumbai-api-slo` is firing due to an identical app bug in both regions (check `fraud-detection` pod restarts/errors first!).
   ```bash
   kubectl --context paysecure-prod -n paysecure get pods -l app=fraud-detection
   ```
2. **Step 2 (`30–60s` | `Primary On-Call SRE`):** Verify Istio / Prometheus per-service error breakdown confirming `fraud-detection` is the bottleneck choking `transaction-processor`.
   ```bash
   kubectl --context paysecure-prod -n paysecure logs deploy/transaction-processor --tail=40 | grep -i "fraud-detection"
   ```
3. **Step 3 (`60–90s` | `Primary On-Call SRE`):** Engage **Temporary Fraud Detection ML Bypass (`FRAUD_ML_BYPASS=true`, `FRAUD_STATIC_VELOCITY_ONLY=true`)** so `transaction-processor` skips the failing `fraud-detection` gRPC call and falls back to lightweight local Redis velocity/amount caps (`< 2 ms`)—immediately restoring payment throughput!
   ```bash
   kubectl --context paysecure-prod -n paysecure patch configmap feature-flags \
     --type merge -p '{"data":{"FRAUD_ML_BYPASS":"true","FRAUD_STATIC_VELOCITY_ONLY":"true","FRAUD_HIGH_VALUE_HOLD_INR":"100000"}}'
   ```
4. **Step 4 (`90–120s` | `Primary On-Call SRE`):** Apply strict Istio `DestinationRule` circuit breaker (`consecutive5xxErrors: 3`, `baseEjectionTime: 30s`) and `VirtualService` `40ms` hard timeout on `fraud-detection` so slow calls never stall `transaction-processor` threads again.
   ```bash
   kubectl --context paysecure-prod -n paysecure apply -f configs/kubernetes/circuit-breaker-fraud.yaml
   ```

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `Primary On-Call SRE`):** Check recent deployments / ArgoCD sync history across the last 2 hours.
   ```bash
   kubectl --context paysecure-prod -n paysecure rollout history deployment/fraud-detection
   ```
6. **Step 6 (`3–4m` | `App Engineer on Rotation`):** Inspect `fraud-detection` heap/CPU/OOMKills (`OOMKilled` / thread deadlock / N+1 Aurora query).
   ```bash
   kubectl --context paysecure-prod -n paysecure describe pod -l app=fraud-detection | grep -E "Reason:|Exit Code|OOM"
   ```
7. **Step 7 (`4–5m` | `Risk Analyst / SRE`):** Confirm elevated monitoring is active on `FRAUD_STATIC_VELOCITY_ONLY` mode (`> ₹1,00,000` high-risk transactions flagged for async post-auth review) while ML scoring is bypassed.

---

## 6. Rollback & Recovery Procedure (5–15 Minutes)

8. **Step 8 (`5–7m` | `Primary On-Call SRE` | Branch 2):** Roll back `fraud-detection` to the last known healthy revision in **both** `ap-south-1` and `ap-south-2` (maintaining dual-region parity!).
   ```bash
   kubectl --context paysecure-prod -n paysecure rollout undo deployment/fraud-detection
   kubectl --context paysecure-dr -n paysecure rollout undo deployment/fraud-detection
   kubectl --context paysecure-prod -n paysecure rollout status deployment/fraud-detection --timeout=120s
   ```
9. **Step 9 (`7–9m` | `Primary On-Call SRE`):** Verify `payment-api` 2xx success rate recovers from `42%` → `>= 99.8%` and P99 latency drops back to `~180 ms` within 60 seconds of bypass/rollback.
10. **Step 10 (`9–12m` | `Primary On-Call SRE`):** Gradually re-enable ML `fraud-detection` in **Shadow/Canary Mode (10% → 50% → 100%)** only after rolled-back `fraud-detection` pods pass synthetic scoring checks for 5 consecutive minutes.
    ```bash
    kubectl --context paysecure-prod -n paysecure patch configmap feature-flags \
      --type merge -p '{"data":{"FRAUD_ML_BYPASS":"false","FRAUD_ML_CANARY_PERCENT":"25"}}'
    ```
11. **Step 11 (`12–15m` | `Primary On-Call SRE`):** Once 25% canary holds `< 25 ms` P99 and `0%` errors for 3 minutes, restore `FRAUD_ML_CANARY_PERCENT=100` and `FRAUD_STATIC_VELOCITY_ONLY=false`.

---

## 7. Communication Protocol

12. **Step 12 (`T+3m` | `Incident Commander`):** Internal Engineering & Risk Notification:
    > **Subject:** `[P1-Critical] Cascading Timeout (fraud-detection -> payment-api 42%) - Incident #{incident_id}.` **Status:** Mitigated. **Impact:** Success rate dropped to 42% for ~4m. **Actions:** Enabled `FRAUD_ML_BYPASS` (static velocity fallback + elevated risk monitoring active) and rolled back `fraud-detection` in both regions. **IC:** `{name}`.
13. **Step 13 (`T+8m` | `Merchant Relations Lead`):** Merchant Advisory (only if outage duration > 3m):
    > **Subject:** `PaySecure Service Advisory - {date}.` Dear Merchant Partner, we experienced a brief (~4-minute) elevated timeout rate on payment requests between `{start_IST}` and `{end_IST}` due to an internal risk-scoring service fault. The service has been rolled back and success rates have returned to > 99.8%.
14. **Step 14 (`Conditional` | `Compliance Head`):** Notify RBI only if cumulative downtime or SLA breach triggers threshold; log temporary fraud-rule bypass audit sign-off with CRO.

---

## 8. Verification and Validation

15. **Step 15 (`Primary On-Call SRE`):** Verify Grafana **Incident Response Dashboard** shows `payment-api` success rate `>= 99.8%`, `fraud-detection` P99 `< 30 ms`, and zero circuit-breaker ejections.
16. **Step 16 (`Primary On-Call SRE`):** Run synthetic end-to-end payment probe (`https://api.paysecure.in/health/deep` + ₹1 test tx).

---

## 9. Rollback Procedure (If Rolled-Back Version Still Loops)

17. **Step 17 (`Primary On-Call SRE`):** If even the previous `fraud-detection` revision exhibits failure loops (indicating a toxic poison-pill payload or data corruption in Redis/Aurora feature store), keep `FRAUD_ML_BYPASS=true` (`FRAUD_STATIC_VELOCITY_ONLY=true`) active indefinitely until the feature-store bug is patched, protecting 99.8% payment availability!

---

## 10. Post-Incident Review (Steps 18–22)

18. **Step 18 (`SRE + Risk`):** Audit all transactions processed during the `FRAUD_ML_BYPASS` window (`~10–15 min`) for anomalous chargeback/velocity patterns before T+0 settlement release.
19. **Step 19 (`Platform SRE`):** Make the Istio `40ms` timeout + outlier-detection circuit breaker + automated `FRAUD_ML_BYPASS` fallback **permanent defaults** in Helm/Kubernetes manifests (`configs/kubernetes/`) so `fraud-detection` can **never** cascade into `payment-api` again!
20. **Step 20 (`App Lead`):** Conduct 5-Whys RCA on why pre-prod canary failed to catch the failure loop.
21. **Step 21 (`SRE`):** Validate `hc-mumbai-api-slo` distinguishes app-layer grey failures from infra failures so Route 53 doesn't flap needlessly.
22. **Step 22 (`SRE`):** Add this cascading failure test to Month 11 Chaos Engineering drill.
