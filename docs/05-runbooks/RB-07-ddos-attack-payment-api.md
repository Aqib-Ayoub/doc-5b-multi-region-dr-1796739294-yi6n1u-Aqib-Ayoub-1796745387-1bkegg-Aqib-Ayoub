# RB-07: DDoS Attack on Payment API (`1,200 TPS` → `150,000+ req/s`)

> **Mitigation SLA:** `< 3m` edge rate-limiting & Shield Engagement (< 5m RTO ceiling) | **RPO:** `0` | **Criticality:** P1-Critical / High (22 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-07` |
| **Scenario Name** | Volumetric / L7 DDoS Attack on Payment API (`150,000+ req/s` — 125x Peak) |
| **Category** | `security` |
| **Severity Classification** | `P1 - Critical` (125x peak traffic threatens 100% merchant API availability) |
| **Affected Components** | AWS Shield Advanced, AWS WAFv2, ALB (`ap-south-1` / `ap-south-2`), `payment-api`, `rate-limiter` (Redis), EKS nodes |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **CloudWatch (`ap-south-1`)** | `ShieldDDoSDetected` | `AWS/DDoSProtection` `DDoSDetected` | `== 1` for `60s` |
| **CloudWatch (`ap-south-1`)** | `ALBSurgeRequestSpike` | `AWS/ApplicationELB` `RequestCount` | `> 10,000 req/s` (`> 8x` peak) for `60s` |
| **Prometheus (`paysecure`)** | `PaymentAPI5xxDuringFlood` | `rate(http_requests_total{status=~"5.."}[1m])` | `> 0.5%` or P99 latency `> 300 ms` |

---

## 3. Impact Assessment

* **Traffic Anomaly:** Incoming requests surge from `1,200 TPS` peak (`55.56 TPS` avg) to **`150,000+ req/s`** (`125x` peak).
* **Risk:** Unmitigated L7 floods exhaust ALB target connections, Redis `rate-limiter` CPU, and `payment-api` pods—blocking `₹34.72L/min` GMV (`₹62,500/min` revenue) across 45,000 legitimate merchants.
* **Regulatory Exposure:** **CERT-In 6-hour mandatory cybersecurity reporting**; **NPCI UPI** `99.95%+` uptime obligation; **PCI DSS Req 12.10**.

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: DDoS Attack Classification & Mitigation

```mermaid
flowchart TD
    A["Alert: RequestCount > 10k/s -> 150k/s / DDoSDetected=1"] --> B{"Step 2: Is attack L3/L4 SYN/UDP flood vs L7 HTTP POST flood?"}
    B -- "L3/L4 Volumetric" --> C["Branch 1: Shield Advanced Automatic Network Mitigation + Engage DRT"]
    B -- "L7 HTTP Flood (/v1/payments)" --> D{"Step 4: Are requests missing valid HMAC Merchant API-Key headers?"}
    D -- "YES (Unauthenticated Flood)" --> E["Branch 2: WAF Edge Rule: Block Missing/Invalid X-PaySecure-Key"]
    D -- "NO (Credentialed/Replay Botnet)" --> F{"Step 6: Concentrated in specific ASNs/IPs?"}
    F -- "YES (Botnet IPs/ASNs)" --> G["Branch 3: Tight WAF Rate-Based Rule (500 req/5m/IP) + Geo/ASN Block"]
    F -- "NO (Distributed Global L7)" --> H["Branch 4: Activate WAF Challenge/Token Validation + Priority Merchant Allowlist"]
```

1. **Step 1 (`0–30s` | `Primary On-Call SRE`):** Verify AWS Shield Advanced automatic DDoS event status and ALB `TargetResponseTime` / `HTTPCode_ELB_5XX_Count`.
   ```bash
   aws shield list-attacks --region us-east-1 \
     --start-time FromInclusive="$(date -u -d '15 minutes ago' +%s)" \
     --query 'AttackSummaries[*].[AttackId,ResourceArn,AttackVectors]' --output json
   ```
2. **Step 2 (`30–60s` | `Security Lead`):** Engage **AWS Shield Response Team (SRT / DRT 24x7)** proactively via Shield API / Sev-1 Support case so custom L7 mitigation ACLs are deployed immediately.
   ```bash
   aws shield associate-drt-role --role-arn arn:aws:iam::123456789012:role/PaySecureShieldDRTRole
   aws support create-case --region us-east-1 \
     --subject "P1 Active DDoS 150k RPS on PaySecure Payment ALB" \
     --severity-code critical --category-code security \
     --communication-body "Attack vector active on api.paysecure.in ALB. DRT proactive engagement requested."
   ```
3. **Step 3 (`60–90s` | `Security Lead`):** Switch AWS WAF rate-based rule `PaySecure-Edge-RateLimit` from `COUNT` or `2,000` down to strict `500 requests / 5 min / IP` (`BLOCK` action), while **exempting verified Tier-1 Merchant NAT IP allowlist** (`IPSet: paysecure-trusted-merchants`).
   ```bash
   aws wafv2 update-web-acl --region ap-south-1 --scope REGIONAL --name paysecure-prod-waf \
     --id "$WAF_ACL_ID" --lock-token "$LOCK_TOKEN" \
     --default-action '{"Allow":{}}' --rules file://configs/monitoring/waf-emergency-ddos-rules.json
   ```
4. **Step 4 (`90–120s` | `Primary On-Call SRE`):** Enable strict **WAF Header Presence Rule** dropping any `POST /v1/payments` missing `X-PaySecure-Key` + `X-PaySecure-Signature` **at the AWS WAF edge** before packets ever reach EKS pods!

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `Security Lead`):** Query WAF sampled requests and top attacking source IPs / ASNs / User-Agents / geo-countries.
   ```bash
   aws wafv2 get-sampled-requests --region ap-south-1 --web-acl-arn "$WAF_ACL_ARN" \
     --rule-metric-name PaySecureEdgeRateLimit --scope REGIONAL \
     --time-window StartTime="$(date -u -d '10 minutes ago' +%s)",EndTime="$(date -u +%s)" --max-items 50
   ```
6. **Step 6 (`3–4m` | `Primary On-Call SRE`):** Check `payment-api` HPA replica count and Redis `rate-limiter` CPU utilization so internal EKS pods do not OOM.
   ```bash
   kubectl --context paysecure-prod -n paysecure get hpa payment-api-hpa
   kubectl --context paysecure-prod -n paysecure top pods -l app=payment-api
   ```
7. **Step 7 (`4–5m` | `Network Engineer`):** Confirm attack is **not** spilling over to `ap-south-2` ALB; ensure `ap-south-2` WAF holds identical emergency rule parity (`FMEA-01`).

---

## 6. Traffic Engineering & Mitigation Procedure (5–15 Minutes)

8. **Step 8 (`5–7m` | `Security Lead`):** Block non-Indian / non-merchant-origin botnet countries via WAF GeoMatch rule (except known global SaaS merchant webhook/cloud CIDRs in allowlist).
9. **Step 9 (`7–9m` | `Primary On-Call SRE`):** Enable **Non-Critical Load Shedding** in `payment-api` (`SHED_PORTAL_AND_ANALYTICS=true`) so 100% of EKS CPU & Aurora connections serve `POST /v1/payments` and `POST /v1/payments/confirm`.
   ```bash
   kubectl --context paysecure-prod -n paysecure patch configmap feature-flags \
     --type merge -p '{"data":{"SHED_PORTAL_AND_ANALYTICS":"true"}}'
   ```
10. **Step 10 (`9–11m` | `Primary On-Call SRE`):** Scale `payment-api` temporarily to `maxReplicas = 30` if legitimate retry surge accompanies attack mitigation.
    ```bash
    kubectl --context paysecure-prod -n paysecure patch hpa payment-api-hpa \
      --type merge -p '{"spec":{"maxReplicas":30}}'
    ```
11. **Step 11 (`11–13m` | `Network Engineer`):** Decision Gate — If `ap-south-1` ALB saturates despite WAF (`> 5%` legitimate 503s), shift 50% of allowlisted merchant traffic via **Route 53 Weighted Routing** to `ap-south-2` (or place **CloudFront + Shield Advanced Edge** in front of both ALBs to absorb L7 floods at global PoPs).
12. **Step 12 (`13–15m` | `Security Lead`):** Verify Shield Advanced **DDoS Cost Protection** case ID is logged so automatic WAF/DTO scaling surcharges during the attack are credited by AWS.

---

## 7. Communication Protocol

13. **Step 13 (`T+4m` | `Incident Commander`):** Internal Engineering Alert:
    > **Subject:** `[P1-Critical] L7/Volumetric DDoS Attack (150k+ RPS) - Incident #{incident_id}.` **Status:** Mitigating. **Impact:** Edge flood absorbed by Shield Advanced + WAF; legitimate merchant traffic protected via `X-PaySecure-Key` edge filter + IP allowlist. **IC:** `{name}`.
14. **Step 14 (`T+10m` | `Merchant Relations Lead`):** Merchant Advisory:
    > **Subject:** `PaySecure Service Advisory - {date}.` Dear Merchant Partner, we are mitigating an elevated external traffic event. Payment processing for authenticated API calls remains operational. Please avoid aggressive un-jittered polling and ensure `X-PaySecure-Key` headers are present on all requests.
15. **Step 15 (`<= 6 Hours` | `CISO`):** Mandatory **CERT-In** & **RBI** Notification (DDoS attack is a reportable cyber incident under CERT-In 2022 Directions).

---

## 8. Verification and Validation

16. **Step 16 (`Primary On-Call SRE`):** Verify WAF `BlockedRequests` absorbs > 99% of malicious 150k req/s while `payment-api` legitimate 2xx success rate returns to `>= 99.8%` and P99 latency `< 200 ms`.
    ```bash
    python3 scripts/health-checks/synthetic_tx_probe.py --endpoint https://api.paysecure.in --region ap-south-1
    ```
17. **Step 17 (`Security Lead`):** Confirm zero false-positive blocks against `paysecure-trusted-merchants` IPSet in WAF logs.

---

## 9. Rollback Procedure

18. **Step 18 (`Security Lead`):** If the tightened `500 req/5m/IP` WAF rate rule blocks a legitimate high-volume merchant sharing a corporate NAT IP, immediately add that merchant's NAT CIDR to `paysecure-trusted-merchants` IPSet (`< 30s` propagation) rather than disabling WAF globally.
19. **Step 19 (`Primary On-Call SRE`):** Once attack subsides for 60 consecutive minutes, restore `SHED_PORTAL_AND_ANALYTICS=false` and relax WAF rate threshold back to `2,000 req/5m/IP`.

---

## 10. Post-Incident Review

20. **Step 20 (`Security Lead`):** Export WAF & Shield attack telemetry, classify attack vectors, and file AWS Shield Cost Protection credit request.
21. **Step 21 (`Platform SRE`):** Pre-stage **Amazon CloudFront** static/API shield edge anchor in Terraform (`modules/security`) if not already fronting ALB.
22. **Step 22 (`Compliance Head`):** Submit CERT-In & RBI post-incident closure summary.
