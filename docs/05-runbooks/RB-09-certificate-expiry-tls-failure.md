# RB-09: Certificate Expiry / TLS Failure (`api.paysecure.in`)

> **RTO Target:** `< 4m` (< 5m regulatory ceiling) | **RPO Target:** `0` | **Criticality:** P2-High (Escalates to P1-Critical if live TLS handshakes fail; 18 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-09` |
| **Scenario Name** | TLS Certificate Expiry or Misconfigured Trust Chain on Payment API |
| **Category** | `infrastructure` |
| **Severity Classification** | `P1 - Critical` (if expired/broken on ALB) / `P2 - High` (if < 7d expiry warning) |
| **Affected Components** | AWS Certificate Manager (ACM `ap-south-1` & `ap-south-2`), ALB HTTPS `:443` Listeners, Istio Ingress / Internal mTLS `cert-manager`, `api.paysecure.in` |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **Synthetic Probe (`ap-south-2`)** | `TLSCertExpiryWarning` | `probe_ssl_earliest_cert_expiry - time()` | `< 30d / 14d / 7d / 24h` (`P2 -> P1`) |
| **Synthetic Probe (`ap-south-2`)** | `TLSHandshakeFailure` | `probe_http_ssl_verify_failed` or TLS `ERR_CERT_DATE_INVALID` | `== 1` for `20s` (`P1`) |
| **CloudWatch (`ap-south-1`)** | `ALBClientTLSNegotiationError` | `AWS/ApplicationELB` `ClientTLSNegotiationErrorCount` | `> 50/min` (`P1`) |

---

## 3. Impact Assessment

* **Scope:** Up to 100% of `45,000` merchants (`55.56–1,200 TPS`, `₹62,500/min` revenue) reject TLS handshakes (`SSLHandshakeException`).
* **Regulatory Exposure:** **PCI DSS v4.0 Req 4.2.1** (valid strong TLS cryptography for CHD in transit), **RBI Master Direction** (if outage > 4h or recurring), **NPCI** `99.95%+` uptime SLA.

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: ACM Edge Expiry vs. Intermediate Chain vs. Internal Istio mTLS

```mermaid
flowchart TD
    A["Alert: TLSHandshakeFailure / ClientTLSNegotiationErrorCount Spike"] --> B{"Step 2: Does ap-south-2 ALB hold a valid, non-expired ACM certificate?"}
    B -- "YES (ap-south-2 cert healthy)" --> C["Branch 1: Immediate Route 53 Failover to ap-south-2 (< 90s) while fixing ap-south-1"]
    B -- "NO (Both regions expired/misconfigured)" --> D{"Step 4: Is failure External ACM Cert vs Internal Istio mTLS CA?"}
    D -- "External ACM (api.paysecure.in)" --> E["Branch 2: Emergency ACM Re-Import / DNS-Validated Issue + ALB Listener Swap"]
    D -- "Internal Istio mTLS Root/Workload CA" --> F["Branch 3: Rotate Istio cert-manager Issuer + Rolling Restart Pods"]
    E --> G{"Step 8: Does Route 53 DNS validation CNAME propagate < 60s?"}
    G -- "YES" --> H["Bind New ACM Cert to ALB Listener :443"]
    G -- "NO (DNS CNAME delay)" --> I["Branch 4: Emergency Import Backup DigiCert/Sectigo Cert into ACM (< 30s)"]
```

1. **Step 1 (`0–30s` | `Primary On-Call SRE`):** Inspect the live TLS certificate chain served by `ap-south-1` and `ap-south-2` ALBs directly.
   ```bash
   echo | openssl s_client -servername api.paysecure.in -connect alb-mumbai.paysecure.in:443 2>/dev/null | openssl x509 -noout -dates -subject -issuer
   echo | openssl s_client -servername api.paysecure.in -connect alb-hyderabad.paysecure.in:443 2>/dev/null | openssl x509 -noout -dates -subject -issuer
   ```
2. **Step 2 (`30–60s` | `Primary On-Call SRE`):** Check AWS ACM certificate status and renewal eligibility in both regions.
   ```bash
   aws acm list-certificates --region ap-south-1 --query 'CertificateSummaryList[*].[CertificateArn,DomainName,Status,NotAfter]' --output table
   aws acm list-certificates --region ap-south-2 --query 'CertificateSummaryList[*].[CertificateArn,DomainName,Status,NotAfter]' --output table
   ```
3. **Step 3 (`60–90s` | `Primary On-Call SRE` | Branch 1):** If `ap-south-2` ALB certificate is valid while `ap-south-1` expired/corrupted, immediately flip Route 53 DNS to `ap-south-2` (`30s` TTL) to restore 100% merchant TLS connectivity in `< 2 minutes`!
4. **Step 4 (`90–120s` | `Security Lead`):** Check `cert-manager` & Istio `istio-ca-secret` inside EKS in case internal pod-to-pod mTLS failed instead of edge ACM.
   ```bash
   kubectl --context paysecure-prod -n istio-system get secret cacerts -o jsonpath='{.data.ca-cert\.pem}' | base64 -d | openssl x509 -noout -dates
   ```

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `Network Engineer`):** Inspect ALB `:443` listener default certificate ARN and SNI certificates in `ap-south-1`.
   ```bash
   aws elbv2 describe-listener-certificates --region ap-south-1 --listener-arn "$ALB_443_LISTENER_ARN"
   ```
6. **Step 6 (`3–4m` | `Network Engineer`):** Check why ACM auto-renewal failed (common cause: Route 53 DNS validation `_acm-challenge` CNAME accidentally deleted or CAA record blocking `amazon.com`).
   ```bash
   dig TXT _acme-challenge.api.paysecure.in
   dig CAA paysecure.in
   ```
7. **Step 7 (`4–5m` | `Security Lead`):** Verify full intermediate trust chain (`fullchain.pem`) is intact (missing intermediate CA breaks Java/Go merchant clients even when browser works).

---

## 6. Emergency Renewal & Recovery Procedure (5–15 Minutes)

8. **Step 8 (`5–7m` | `Security Lead` | Branch 2):** Request a fresh DNS-validated ACM certificate in `ap-south-1` (and `ap-south-2`) and immediately upsert the validation CNAME into Route 53 (`Z0123456789PAYSECURE`).
   ```bash
   NEW_CERT_ARN=$(aws acm request-certificate --region ap-south-1 --domain-name api.paysecure.in \
     --subject-alternative-names "*.paysecure.in" --validation-method DNS --query 'CertificateArn' --output text)
   ```
9. **Step 9 (`5–7m` | `Security Lead` | Branch 4 — Fast Alternative):** If ACM DNS validation takes > 2 minutes, import PaySecure's pre-provisioned backup DigiCert EV/OV certificate from AWS Secrets Manager (`paysecure/tls/backup-cert`) directly into ACM (`< 15s`!).
   ```bash
   aws acm import-certificate --region ap-south-1 --certificate fileb:///tmp/cert.pem \
     --private-key fileb:///tmp/privkey.pem --certificate-chain fileb:///tmp/chain.pem
   ```
10. **Step 10 (`7–9m` | `Network Engineer`):** Bind the valid `$NEW_CERT_ARN` to the ALB HTTPS `:443` listener with security policy `ELBSecurityPolicy-TLS13-1-2-2021-06` (TLS 1.3 enforced).
    ```bash
    aws elbv2 modify-listener --region ap-south-1 --listener-arn "$ALB_443_LISTENER_ARN" \
      --certificates CertificateArn="$NEW_CERT_ARN" --ssl-policy ELBSecurityPolicy-TLS13-1-2-2021-06
    ```
11. **Step 11 (`9–11m` | `Primary On-Call SRE` | Branch 3 — If Istio mTLS Expired):** Renew `cert-manager` CA secret and restart `istiod` + `paysecure` / `paysecure-cde` pods cleanly (`RollingUpdate`, `maxUnavailable: 0`).
    ```bash
    kubectl --context paysecure-prod -n cert-manager delete secret istio-ca-key-pair && cmctl renew -n istio-system istio-ca
    kubectl --context paysecure-prod -n paysecure rollout restart deploy
    ```
12. **Step 12 (`11–13m` | `Primary On-Call SRE`):** Run cross-client TLS verification matrix (`curl` OpenSSL, Java 17/21 `HttpsURLConnection`, Python `requests`, Go `net/http`) to verify zero intermediate chain or SNI issues.

---

## 7. Communication Protocol

13. **Step 13 (`T+3m` | `Incident Commander`):** Internal Engineering Alert:
    > **Subject:** `[P1-Critical] TLS Certificate Failure (api.paysecure.in) - Incident #{incident_id}.` **Status:** Mitigating. **Impact:** Merchant TLS handshakes failing. **Actions:** Traffic routed to healthy `ap-south-2` ALB / Emergency ACM cert bound to `ap-south-1` listener. **IC:** `{name}`.
14. **Step 14 (`T+10m` | `Merchant Relations Lead`):** Merchant Advisory (only if outage exceeded 2m or pinned-cert SDK update needed):
    > **Subject:** `PaySecure Service Advisory - {date}.` Dear Merchant Partner, a TLS certificate issue on `api.paysecure.in` was resolved at `{time_IST}`. All payment rails are operational. If your backend pins leaf certificates rather than Root CA, please refresh via our portal.

---

## 8. Verification and Validation

15. **Step 15 (`Security Lead`):** Verify `openssl s_client -connect api.paysecure.in:443 -verify_return_error` exits `0` with `Verify return code: 0 (ok)` and TLS 1.3 negotiated; verify `ClientTLSNegotiationErrorCount == 0`.
16. **Step 16 (`Primary On-Call SRE`):** Verify synthetic transaction test passes (`https://api.paysecure.in/health/deep` → `200 OK`).

---

## 9. Rollback Procedure

17. **Step 17 (`Network Engineer`):** If the newly bound certificate lacks a SAN (`*.paysecure.in`) or intermediate chain for legacy Java 8 clients, revert `modify-listener` back to the pre-staged valid DigiCert backup ACM ARN or keep Route 53 pointed at `ap-south-2` ALB (`< 30s`).

---

## 10. Post-Incident Review

18. **Step 18 (`Platform SRE + Security`):** Conduct 5-Whys RCA on why 30/14/7/1-day expiry alerts or ACM validation CNAMEs failed, add Terraform protection (`prevent_destroy = true`) on `_acme-challenge` DNS records, and verify automated renewal testing in Month 7 DR drill.
