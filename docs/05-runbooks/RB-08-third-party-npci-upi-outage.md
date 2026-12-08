# RB-08: Third-Party Payment Network Outage (NPCI / UPI Nationwide Outage)

> **Mitigation SLA:** `< 3m` rail circuit-breaker & merchant advisory (< 5m ceiling) | **RPO:** `0` | **Criticality:** P2-High (18 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-08` |
| **Scenario Name** | Nationwide Third-Party NPCI UPI Network Outage |
| **Category** | `external` |
| **Severity Classification** | `P2 - High` |
| **Affected Components** | `transaction-processor` (UPI adapter), Transit Gateway NPCI/Sponsor-Bank VPNs, `merchant-portal`, `reconciliation-worker`, `notification-service` |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **Prometheus (`paysecure`)** | `NPCIUPIRailFailure` | `payment_rail_success_rate{rail="UPI"}` `< 85%` while `payment_rail_success_rate{rail="CARDS"} >= 99%` | `2` consecutive minutes |
| **Prometheus (`paysecure`)** | `UPISwitchTimeoutSpike` | `npci_reqpay_timeout_rate` (`U16` / `91` / socket timeout) | `> 20%` for `60s` |
| **Synthetic (`ap-south-2`)** | `InternalInfraHealthyButUPIFail` | `hc-paysecure-mumbai-composite == HEALTHY` AND `upi_canary_success == 0` | `2` checks |

---

## 3. Impact Assessment

* **Scope:** UPI accounts for ~65–70% of PaySecure's daily tx count (`~36–39 avg TPS` / `~800 peak TPS` affected), while **Credit/Debit Cards, Net Banking, Wallets, and BNPL remain 100% healthy**.
* **Revenue Exposure:** Up to `~₹24L/hr` (`₹40,000/min`) if merchants abandon checkout without switching to Cards/Wallets.
* **Regulatory Exposure:** **No RBI/NPCI penalty against PaySecure** because failure originates upstream at NPCI (`external` root cause)—**provided** PaySecure accurately distinguishes external failure, avoids triggering a needless AWS region failover, and reconciles `DEEMED` UPI transactions accurately!

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: External NPCI Outage vs. PaySecure Internal/VPN Failure

```mermaid
flowchart TD
    A["Alert: UPI Success Rate < 85% while Cards >= 99%"] --> B{"Step 2: Does ap-south-2 UPI synthetic probe ALSO fail via Sponsor Bank B?"}
    B -- "NO (ap-south-2 succeeds)" --> C["Branch 1: Mumbai Sponsor Bank VPN Issue -> Route UPI via ap-south-2 TGW"]
    B -- "YES (Both regions & Sponsor Banks fail)" --> D["Branch 2: Nationwide NPCI Outage Confirmed! Suppress AWS DR Failover"]
    D --> E{"Step 5: Are NPCI responses HTTP 5xx/Timeout vs explicit NPCI Error Codes?"}
    E -- "Timeouts (Risk of DEEMED tx)" --> F["Branch 3: Trip UPI Circuit Breaker + Queue Reconcile Polling"]
    E -- "Explicit NPCI Rejects" --> G["Branch 4: Show Checkout Fallback Banner (Use Cards/Wallets/BNPL)"]
    F --> H{"Step 10: NPCI Canary Probe Recovers >= 98%?"}
    H -- "YES" --> I["Half-Open Ramp (10% -> 50% -> 100%) + Trigger ReqChkTxn Recon"]
    H -- "NO" --> J["Keep UPI Degraded Banner + Notify Merchants Every 15m"]
```

1. **Step 1 (`0–30s` | `Primary On-Call SRE`):** Confirm PaySecure's own compute, Aurora, DynamoDB, Redis, and Cards/NetBanking rails are **100% healthy** (`SuccessRate >= 99.5%`)—do **NOT** trigger an AWS region failover (`RB-01`)!
   ```bash
   curl -s https://api.paysecure.in/health/deep | jq '.rails'
   ```
2. **Step 2 (`30–60s` | `Primary On-Call SRE`):** Test UPI connectivity from **both** `ap-south-1` and `ap-south-2` sponsor bank VPNs to rule out a single-region bank tunnel fault.
   ```bash
   kubectl --context paysecure-dr -n paysecure exec deploy/health-monitor -- \
     curl -sk --max-time 3 https://upi-switch-probe.internal/ping
   ```
3. **Step 3 (`60–90s` | `Primary On-Call SRE`):** Activate **UPI Rail Circuit Breaker (`UPI_DEGRADED_MODE=true`)** so `transaction-processor` fails fast (`< 50 ms`) instead of exhausting thread pools waiting 30s on dead NPCI sockets, and dynamically promotes **Cards / NetBanking / Wallets** on PaySecure's hosted checkout!
   ```bash
   kubectl --context paysecure-prod -n paysecure patch configmap feature-flags \
     --type merge -p '{"data":{"UPI_DEGRADED_MODE":"true","CHECKOUT_PROMOTE_CARDS":"true"}}'
   ```
4. **Step 4 (`90–120s` | `Incident Commander`):** Declare `P2-High External Rail Outage (NPCI UPI)` and enable automated 60-second NPCI restoration canary probing.

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `Data Engineer`):** Query `transaction-processor` logs for exact NPCI response codes (`91` Switch Inoperative, `U16` Risk threshold, `ZT` Timeout) and isolate `PENDING_NPCI` transactions requiring `ReqChkTxn` verification.
   ```bash
   kubectl --context paysecure-prod -n paysecure logs deploy/transaction-processor --since=5m | grep -E "NPCI_ERR|TIMEOUT" | tail -n 30
   ```
6. **Step 6 (`3–4m` | `Network Engineer`):** Confirm Sponsor Bank IPsec VPN tunnels in `ap-south-1` and `ap-south-2` show `UP` and normal BGP packet counters (proving external NPCI outage rather than PaySecure VPN outage).
   ```bash
   aws ec2 describe-vpn-connections --region ap-south-1 --query 'VpnConnections[*].[VpnConnectionId,VgwTelemetry[*].[Status,StatusMessage]]' --output table
   ```
7. **Step 7 (`4–5m` | `Merchant Relations`):** Cross-check NPCI NOC status bulletin / Sponsor Bank NOC WhatsApp/email alerts for official ETA.

---

## 6. Mitigation, Queuing & Recovery Procedure (5–15+ Minutes)

8. **Step 8 (`5–7m` | `Primary On-Call SRE`):** Route all ambiguous timed-out UPI transactions (`STATE=DISPATCHED_TO_RAIL`) into Kafka topic `upi-deemed-recon-queue` for automated deferred `ReqChkTxn` verification (prevents duplicate customer debits).
   ```bash
   kubectl --context paysecure-prod -n paysecure scale deployment/upi-recon-poller --replicas=6
   ```
9. **Step 9 (`7–9m` | `Primary On-Call SRE`):** Enable **UPI Intent Retry-Later / Fallback Mode** on `merchant-portal` and Checkout API: return structured `503` with `recommended_alternatives: ["CARD","NETBANKING","WALLET"]` so merchants recover lost UPI conversion via Cards/Wallets.
10. **Step 10 (`Continuous` | `Automated Canary`):** `health-monitor` sends 1 UPI VPA validation probe every 60s; wait until NPCI canary achieves **>= 98% success over 3 consecutive minutes** before reopening UPI traffic.
11. **Step 11 (`Upon Restoration` | `Primary On-Call SRE`):** Execute staged half-open ramp (`10% → 50% → 100%` UPI traffic over 5 minutes) to prevent a post-outage retry tsunami from knocking NPCI back down.
    ```bash
    kubectl --context paysecure-prod -n paysecure patch configmap feature-flags \
      --type merge -p '{"data":{"UPI_DEGRADED_MODE":"false","UPI_TRAFFIC_PERCENT":"25"}}'
    # After 2m healthy:
    kubectl --context paysecure-prod -n paysecure patch configmap feature-flags \
      --type merge -p '{"data":{"UPI_TRAFFIC_PERCENT":"100","CHECKOUT_PROMOTE_CARDS":"false"}}'
    ```
12. **Step 12 (`Post-Restoration` | `Data Engineer`):** Run `upi-recon-poller` against all queued `DEEMED` / `PENDING_NPCI` transactions via NPCI `ReqChkTxn`, deliver final webhooks (`SUCCESS` or `FAILED`), and update Aurora before T+0 settlement closes.

---

## 7. Communication Protocol

13. **Step 13 (`T+3m` | `Incident Commander`):** Internal Engineering Alert:
    > **Subject:** `[P2-High] External NPCI UPI Network Outage - Incident #{incident_id}.` **Status:** Mitigating. **Impact:** UPI rail failing upstream at NPCI; Cards/NetBanking/Wallets 100% healthy. **Actions:** UPI circuit breaker active, Checkout fallback promoted, `DEEMED` tx queued for `ReqChkTxn`. **IC:** `{name}`.
14. **Step 14 (`T+5m` | `Merchant Relations Lead`):** Merchant Advisory:
    > **Subject:** `PaySecure Service Advisory (External NPCI UPI Disruption) - {date}.` Dear Merchant Partner, the national NPCI UPI network is currently experiencing intermittent failures affecting all payment gateways. **Payment methods affected:** UPI. **Payment methods operational:** Credit/Debit Cards, Net Banking, Wallets, and BNPL (100% operational). Our checkout automatically prompts customers to use alternate methods. Updates every 15 minutes.
15. **Step 15 (`External / No RBI Fault` | `Compliance Head`):** Document external NPCI incident reference ID; no RBI penalty report required against PaySecure unless PaySecure's `DEEMED` reconciliation fails SLA.

---

## 8. Verification and Validation

16. **Step 16 (`Primary On-Call SRE`):** Verify `payment_rail_success_rate{rail="UPI"} >= 99.0%` on Grafana **Merchant Impact Dashboard** and `upi-deemed-recon-queue` lag `== 0`.

---

## 9. Rollback Procedure

17. **Step 17 (`Primary On-Call SRE`):** If NPCI relapses during `25% → 100%` ramp (`success rate < 95%`), immediately flip `UPI_DEGRADED_MODE=true` again in `< 10s` via ConfigMap patch until NPCI NOC confirms full stability.

---

## 10. Post-Incident Review

18. **Step 18 (`IC + Data Engineer`):** Reconcile 100% of `DEEMED` UPI transactions with Sponsor Bank T+0 NPCI dispute/settlement file, verify zero un-notified merchants, and tune circuit-breaker half-open ramp thresholds.
