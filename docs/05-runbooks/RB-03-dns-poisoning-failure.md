# RB-03: DNS Poisoning / Route 53 Infrastructure Failure

> **RTO Target:** `< 4m` (for Route 53 outage or hijack mitigation) | **RPO Target:** `0` | **Criticality:** P1-Critical (22 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-03` |
| **Scenario Name** | DNS Poisoning / Unauthorized DNS Hijack / Route 53 Service Failure |
| **Category** | `security` |
| **Severity Classification** | `P1 - Critical` |
| **Affected Components** | Amazon Route 53 Hosted Zone (`Z0123456789PAYSECURE`), DNSSEC (`paysecure.in`), merchant API resolution (`api.paysecure.in`), ALB endpoints |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **External Synthetic (`ap-south-2` + `ap-southeast-1`)** | `DNSResolutionMismatch` | Resolved IP for `api.paysecure.in` not in approved `ap-south-1`/`ap-south-2` ALB CIDR list | `Any mismatch` (`60s` check) |
| **External DNSSEC Probe** | `DNSSECValidationFailure` | `SERVFAIL` or invalid RRSIG/DS signature on `paysecure.in` | `>= 2` global resolvers fail |
| **CloudTrail (`us-east-1`)** | `UnauthorizedRoute53Change` | `ChangeResourceRecordSets` / `DeleteHostedZone` by non-automation IAM principal | `>= 1` event |

---

## 3. Impact Assessment

* **Traffic Impact:** Up to 100% of `45,000` merchants (`55.56–1,200 TPS`, `₹62,500/min` revenue) redirected to rogue IP (if poisoned) or unable to resolve (`NXDOMAIN/SERVFAIL`).
* **Security & Regulatory Exposure:** Severe MITM / credential theft risk; **CERT-In mandatory reporting within 6 hours**; **RBI Master Direction** & **PCI DSS v4.0 Req 12.10** breach escalation.

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: DNS Hijack vs. Route 53 Outage

```mermaid
flowchart TD
    A["Alert: DNS Resolution Mismatch / DNSSEC SERVFAIL"] --> B{"Step 2: Does Route 53 authoritative zone contain unauthorized records?"}
    B -- "YES (Zone Tampered)" --> C["Branch 1: Security Compromise! Lock IAM + Revert Records + Rotate Keys"]
    B -- "NO (Zone Clean)" --> D{"Step 4: Is Route 53 control/data plane down globally?"}
    D -- "YES (AWS Route 53 Outage)" --> E["Branch 2: Activate Secondary DNS Provider (Cloudflare/NS1) + Partner Direct IP"]
    D -- "NO (ISP Recursive Cache Poisoned)" --> F{"Step 6: Does DNSSEC validate cleanly on 8.8.8.8 / 1.1.1.1?"}
    F -- "YES (Local ISP Poisoning)" --> G["Branch 3: Publish ISP Advisory + Lower TTL to 10s + Direct IP for Tier-1"]
    F -- "NO (Broken RRSIG/KSK)" --> H["Branch 4: Emergency DNSSEC Resign / DS Rollback at Registrar"]
```

1. **Step 1 (`0–30s` | `Primary On-Call SRE`):** Query multiple authoritative & public resolvers (`8.8.8.8`, `1.1.1.1`, Route 53 NS) to verify resolved IPs against known PaySecure ALB Elastic IPs/ALBs.
   ```bash
   python3 scripts/health-checks/dns_integrity_check.py --domain api.paysecure.in --expected-regions ap-south-1,ap-south-2
   ```
2. **Step 2 (`30–60s` | `Security Lead`):** Audit recent Route 53 mutations in CloudTrail (`us-east-1`, where Route 53 global API logs reside).
   ```bash
   aws cloudtrail lookup-events --region us-east-1 \
     --lookup-attributes AttributeKey=EventSource,AttributeValue=route53.amazonaws.com \
     --start-time "$(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%S)" \
     --query 'Events[*].[EventTime,EventName,Username]' --output table
   ```
3. **Step 3 (`60–90s` | `Security Lead`):** If unauthorized IAM change detected, immediately revoke active IAM sessions & attach explicit `DenyRoute53All` quarantine policy to compromised IAM user/role.
   ```bash
   aws iam put-user-policy --user-name "$COMPROMISED_USER" --policy-name EmergencyQuarantine \
     --policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Deny","Action":"*","Resource":"*"}]}'
   ```
4. **Step 4 (`90–120s` | `Network Engineer`):** Confirm whether Route 53 itself is experiencing a control/data-plane outage via AWS Health API (`us-east-1`).
   ```bash
   aws health describe-events --region us-east-1 --filter services=ROUTE53,eventStatusCodes=open
   ```

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `Network Engineer`):** Dump current live Route 53 zone records and compare checksum against Git-stored `docs/04-dns-failover/route53-config.json`.
   ```bash
   aws route53 list-resource-record-sets --hosted-zone-id Z0123456789PAYSECURE \
     --query "ResourceRecordSets[?Name=='api.paysecure.in.']" --output json
   ```
6. **Step 6 (`3–4m` | `Security Lead`):** Validate DNSSEC chain (`RRSIG`, `DNSKEY`, `DS`) using `dig +dnssec`.
   ```bash
   dig +dnssec api.paysecure.in @8.8.8.8
   aws route53 get-dnssec --hosted-zone-id Z0123456789PAYSECURE
   ```
7. **Step 7 (`4–5m` | `Primary On-Call SRE`):** Verify backend ALB & EKS health directly via ALB hostname (bypassing `api.paysecure.in`) to confirm infrastructure itself is intact.
   ```bash
   curl -sk --resolve api.paysecure.in:443:$(dig +short dualstack.paysecure-prod-alb-mumbai-112233.ap-south-1.elb.amazonaws.com | head -n1) \
     https://api.paysecure.in/health/deep
   ```

---

## 6. Failover & Mitigation Procedure (5–15 Minutes)

8. **Step 8 (`5–7m` | `Network Engineer` | Branch 1 — Zone Tampered):** Restore clean Route 53 records from Git-signed `route53-config.json` with `TTL=10s` to flush poisoned caches rapidly.
   ```bash
   aws route53 change-resource-record-sets --hosted-zone-id Z0123456789PAYSECURE \
     --change-batch file://docs/04-dns-failover/route53-config.json
   ```
9. **Step 9 (`7–9m` | `Network Engineer` | Branch 2 — Route 53 Service Failure):** Activate secondary DNS failover provider (Cloudflare Secondary DNS / NS1) by updating Registrar NS records or switching Global Accelerator Anycast static IPs.
   ```bash
   # Trigger pre-staged secondary DNS activation script (updates Cloudflare zone to active)
   curl -sX PATCH "https://api.cloudflare.com/client/v4/zones/$CF_ZONE_ID/dns_records/$CF_REC_ID" \
     -H "Authorization: Bearer $CF_TOKEN" -H "Content-Type: application/json" \
     --data '{"proxied":true,"ttl":30}'
   ```
10. **Step 10 (`9–11m` | `Merchant Relations / Network`):** Issue signed **Static Direct-IP / Global Accelerator Emergency Endpoint** (`198.51.100.x` Anycast) via secure partner webhook/VPN portal for top 50 Tier-1 merchants & NPCI/Acquirers.
11. **Step 11 (`11–13m` | `Security Lead`):** If registrar account or IAM credentials were compromised, rotate AWS root/IAM access keys, Secrets Manager API tokens, and open Sev-1 AWS Support Enterprise ticket.
    ```bash
    aws support create-case --region us-east-1 \
      --subject "P1 Security: Route 53 DNS Hijack / Resolution Failure - paysecure.in" \
      --severity-code critical --category-code security \
      --communication-body "HostedZone Z0123456789PAYSECURE impacted. Requesting immediate DNS edge cache purge & propagation assistance."
    ```
12. **Step 12 (`13–15m` | `Security Lead`):** Audit ALB/WAF logs & GuardDuty findings for any client traffic intercepted by rogue endpoints or anomalous TLS certificate warnings.

---

## 7. Communication Protocol

13. **Step 13 (`T+3m` | `Incident Commander`):** Internal Engineering Alert:
    > **Subject:** `[P1-Critical] DNS Poisoning / Route 53 Failure - Incident #{incident_id}.` **Status:** Mitigating. **Impact:** `api.paysecure.in` resolving incorrectly; TLS pinning blocked rogue MITM. **Actions:** Restored authoritative zone / activated secondary DNS & Global Accelerator IP bypass. **IC:** `{name}`.
14. **Step 14 (`T+10m` | `Merchant Relations Lead`):** Merchant Advisory:
    > **Subject:** `PaySecure Urgent DNS & Connectivity Advisory - {date}.` Dear Merchant Partner, an external DNS resolution issue is affecting `api.paysecure.in`. Please flush local DNS caches (`TTL=10s` active) or connect via our static Anycast endpoint `{anycast_ip}` with Host header `api.paysecure.in` (TLS certificate pinning enforced).
15. **Step 15 (`<= 6 hours` | `CISO`):** Mandatory **CERT-In** & **RBI** Cybersecurity Incident Notification:
    > **To:** CERT-In (`incident@cert-in.org.in`) & RBI DPSS. **From:** PaySecure Gateway Private Limited (PPA `{number}`). **Classification:** P1-Security (DNS Integrity). **Detection:** `{timestamp_IST}`. **Containment:** Unauthorized IAM revoked, DNSSEC verified, secondary DNS active. **Contact:** `{CISO_name}`.

---

## 8. Verification and Validation

16. **Step 16 (`Network Engineer`):** Confirm global DNS propagation returns valid PaySecure ALB/Anycast IPs across 100% of probe locations (`dns_integrity_check.py`).
    ```bash
    python3 scripts/health-checks/dns_integrity_check.py --domain api.paysecure.in --expected-regions ap-south-1,ap-south-2 --strict
    ```
17. **Step 17 (`Primary On-Call SRE`):** Execute synthetic payment transaction via public DNS and confirm TLS cert fingerprint matches PaySecure ACM ARN + HTTP `200 OK`.

---

## 9. Rollback Procedure

18. **Step 18 (`Network Engineer`):** Once Route 53 stabilizes and IAM lockdown is verified, shift Registrar NS records / Cloudflare proxy back to Route 53 (`TTL=30s` restored in `route53-config.json`), monitoring global resolution every 60s for 2 hours.
19. **Step 19 (`Security Lead`):** Revert temporary `TTL=10s` override back to `TTL=30s` only after recursive poison caches expire (`>= 24h`).

---

## 10. Post-Incident Review

20. **Step 20 (`Security Lead`):** Reconstruct CloudTrail timeline and conduct 5-Whys RCA on IAM/registrar/DNSSEC weak link.
21. **Step 21 (`Platform SRE`):** Enable registrar-level **Registry Lock** and AWS SCP restricting `route53:ChangeResourceRecordSets` exclusively to signed GitOps pipeline OIDC roles.
22. **Step 22 (`Compliance Head`):** Confirm CERT-In 6-hour & 30-day closure reports filed and update PCI DSS Req 12.10 audit evidence.
