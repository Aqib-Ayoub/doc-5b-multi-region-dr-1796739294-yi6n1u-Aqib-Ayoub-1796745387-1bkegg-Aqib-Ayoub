# RB-06: Cryptographic Key Compromise (AWS KMS Multi-Region CMK)

> **Containment SLA:** `< 15m` key isolation & rotation | **Re-Encryption SLA:** `< 4h` zero-downtime background sweep | **Regulatory Notification:** PCI DSS **72-hour** + CERT-In **6-hour** + RBI **6-hour** | **Criticality:** P1-Critical (30 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-06` |
| **Scenario Name** | AWS KMS Multi-Region Encryption Key Compromise (`mrk-paysecure-cde`) |
| **Category** | `security` |
| **Severity Classification** | `P1 - Critical` |
| **Affected Components** | AWS KMS Multi-Region CMK (`mrk-*` in `ap-south-1` & `ap-south-2`), Aurora CDE Token Vault, S3 Audit/Settlement Buckets, Secrets Manager, `tokenisation-service` |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **CloudWatch / GuardDuty** | `KMSUsageVolumeAnomaly` | `AWS/KMS` `Decrypt` API call rate per hour | `> 3x` normal hourly baseline (`P1 - Critical`) |
| **GuardDuty (`ap-south-1`/`2`)** | `UnauthorizedKMSAccess` | `Discovery:IAMUser/AnomalousBehavior` or `Decrypt` from non-CDE IAM role | `>= 1` finding |
| **CloudTrail Alert** | `KMSKeyPolicyModified` | `PutKeyPolicy`, `CreateGrant`, or `ReplicateKey` outside GitOps CI role | `>= 1` API event |

---

## 3. Impact Assessment

* **Blast Radius:** All tokenised cardholder data (`tokenised_cards`), encrypted merchant bank accounts, and S3 audit files encrypted under the compromised `mrk-*` key material.
* **Production Constraint:** Calling `ScheduleKeyDeletion` or `DisableKey` *before* re-encrypting or rotating alias targets causes an immediate **100% payment outage**! Containment must isolate the *compromised IAM principal/network path* first, then perform **zero-downtime envelope key rotation**.
* **Regulatory Exposure:** **PCI DSS v4.0 Req 3.6 & 12.10** (**72-hour** breach notification to card brands/acquirer + PFI forensics), **CERT-In (6-hour mandatory cyber reporting)**, **RBI Master Direction (6-hour reporting)**, **IT Act Sec 43A** negligence liability.

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: KMS Compromise Containment & Zero-Downtime Re-Encryption

```mermaid
flowchart TD
    A["Alert: KMS Decrypt > 3x Baseline / Unauthorized IAM Principal"] --> B{"Step 2: Is anomaly from compromised IAM Role vs leaked external cred?"}
    B -- "Compromised IAM Role / Pod" --> C["Branch 1: Revoke IAM Sessions + Quarantine Pod/Node Immediately"]
    B -- "Key Policy Tampered / Unknown Principal" --> D["Branch 2: Restore Clean KMS Key Policy + Block Non-VPC Calls"]
    C --> E{"Step 5: Did attacker exfiltrate ciphertext (Aurora/S3) OR only call KMS?"}
    D --> E
    E -- "KMS Calls Only (No DB/S3 Dump)" --> F["Branch 3: Create New KMS MRK v2 -> Update Alias -> Background Re-Encrypt"]
    E -- "Confirmed DB/S3 + Key Material Exposure" --> G["Branch 4: Full Emergency Token Rotation + Card Network Reissuance"]
    F --> H{"Step 14: Are ap-south-1 & ap-south-2 mrk-v2 replicas active?"}
    H -- "YES" --> I["Execute Zero-Downtime Dual-Key Read / New-Key Write Cutover"]
    H -- "NO" --> J["Wait for KMS ReplicateKey Sync (< 30s) Before Writing"]
```

1. **Step 1 (`0–30s` | `Security Lead`):** Query CloudTrail (`ap-south-1` and `ap-south-2`) for the exact IAM principal, source IP, and `kms:Decrypt` target key ID over the last 2 hours.
   ```bash
   aws cloudtrail lookup-events --region ap-south-1 \
     --lookup-attributes AttributeKey=EventName,AttributeValue=Decrypt \
     --start-time "$(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%S)" \
     --query 'Events[*].[EventTime,Username,CloudTrailEvent]' --output text | head -n 40
   ```
2. **Step 2 (`30–60s` | `Security Lead`):** Immediately revoke all active STS sessions and attach an explicit `DenyAll` policy to the suspected compromised IAM user/role.
   ```bash
   aws iam put-role-policy --role-name "$COMPROMISED_ROLE" --policy-name EmergencySessionDeny \
     --policy-document "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Deny\",\"Action\":\"*\",\"Resource\":\"*\",\"Condition\":{\"DateLessThan\":{\"aws:TokenIssueTime\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}}}]}"
   ```
3. **Step 3 (`60–90s` | `Security Lead`):** Tighten the compromised KMS Key Policy (`PutKeyPolicy`) to restrict `kms:Decrypt` strictly to verified `aws:SourceVpce` (PrivateLink endpoints in `ap-south-1` and `ap-south-2`) and `tokenisation-service` IRSA role only.
   ```bash
   aws kms put-key-policy --region ap-south-1 --key-id "$OLD_MRK_ID" --policy-name default \
     --policy file://configs/terraform/modules/security/kms-emergency-lockdown-policy.json
   ```
4. **Step 4 (`90–120s` | `Incident Commander`):** Page CISO, PCI QSA Liaison, and DBA on rotation; open immutable forensic evidence S3 bucket snapshot (`S3 Object Lock`).

---

## 5. Diagnostic Steps (2–5 Minutes)

5. **Step 5 (`2–3m` | `Security Lead`):** Inspect GuardDuty findings and VPC Flow Logs to determine whether Aurora CDE dumps or S3 objects were exfiltrated alongside KMS calls.
   ```bash
   aws guardduty list-findings --region ap-south-1 --detector-id "$GD_DETECTOR_ID" \
     --finding-criteria '{"Criterion":{"severity":{"Gte":7}}}'
   ```
6. **Step 6 (`3–4m` | `DBA on Rotation`):** Audit Aurora PostgreSQL `pgaudit` logs for anomalous bulk `SELECT * FROM cde.tokenised_cards` queries.
   ```bash
   aws logs filter-log-events --region ap-south-1 --log-group-name /aws/rds/cluster/paysecure-primary/postgresql \
     --filter-pattern "tokenised_cards" --start-time "$(($(date +%s)*1000 - 7200000))"
   ```
7. **Step 7 (`4–5m` | `Security Lead`):** Check all downstream resources referencing `alias/paysecure-cde-cmk` (Aurora, Secrets Manager, S3, EBS, EKS secrets encryption) across both `ap-south-1` and `ap-south-2`.
   ```bash
   aws kms list-aliases --region ap-south-1 --query "Aliases[?contains(AliasName,'paysecure')]"
   ```

---

## 6. Emergency Key Rotation & Zero-Downtime Re-Encryption Procedure (5–20 Minutes + Background Sweep)

8. **Step 8 (`5–6m` | `Security Lead`):** Create a **brand-new Multi-Region Primary KMS Key (`mrk-v2`)** in `ap-south-1` with strict India-only key policy.
   ```bash
   NEW_KEY_ARN=$(aws kms create-key --region ap-south-1 --multi-region \
     --description "PaySecure CDE CMK v2 Emergency Rotation" \
     --policy file://configs/terraform/modules/security/kms-strict-cde-policy.json \
     --query 'KeyMetadata.Arn' --output text)
   ```
9. **Step 9 (`6–7m` | `Security Lead`):** Replicate `mrk-v2` strictly to **`ap-south-2` (Hyderabad)** to maintain DR readiness.
   ```bash
   aws kms replicate-key --region ap-south-1 --key-id "$NEW_KEY_ARN" --replica-region ap-south-2 \
     --policy file://configs/terraform/modules/security/kms-strict-cde-policy.json
   ```
10. **Step 10 (`7–8m` | `Primary On-Call SRE`):** Update `tokenisation-service` to **Dual-Key Read / New-Key Write** (`ENCRYPT_KEY_ID=$NEW_KEY_ARN`, `DECRYPT_ALLOWED_KEYS=$NEW_KEY_ARN,$OLD_MRK_ID`) and rolling-restart pods in both regions (`maxUnavailable: 0` → **zero downtime**!).
    ```bash
    kubectl --context paysecure-prod -n paysecure-cde set env deploy/tokenisation-service ENCRYPT_KMS_KEY_ID="$NEW_KEY_ARN"
    kubectl --context paysecure-dr -n paysecure-cde set env deploy/tokenisation-service ENCRYPT_KMS_KEY_ID="$NEW_KEY_ARN"
    ```
11. **Step 11 (`8–10m` | `Security Lead`):** Rotate KMS aliases (`alias/paysecure-cde-cmk`) in `ap-south-1` and `ap-south-2` to point to `mrk-v2` (and trigger immediate Secrets Manager rotation for DB/API secrets).
    ```bash
    aws kms update-alias --region ap-south-1 --alias-name alias/paysecure-cde-cmk --target-key-id "$NEW_KEY_ARN"
    aws kms update-alias --region ap-south-2 --alias-name alias/paysecure-cde-cmk --target-key-id "$NEW_KEY_ARN"
    aws secretsmanager rotate-secret --region ap-south-1 --secret-id paysecure/prod/aurora-creds
    ```
12. **Step 12 (`10–13m` | `DBA on Rotation`):** Launch throttled, zero-downtime **envelope re-encryption worker** (`500 rows/batch`, `20 ms` pacer so Aurora lag stays `< 500 ms`) to re-wrap every row in `cde.tokenised_cards` under `mrk-v2`.
    ```bash
    kubectl --context paysecure-prod -n paysecure-cde create job --from=cronjob/cde-key-reencrypt emergency-reencrypt-$(date +%s)
    ```
13. **Step 13 (`13–15m` | `Platform SRE`):** Re-encrypt S3 objects in audit/settlement buckets using S3 Batch Operations (`Copy` in-place with `SSE-KMS=$NEW_KEY_ARN`) and confirm S3 RTC replicates re-encrypted objects to `ap-south-2`.
14. **Step 14 (`15–18m` | `DBA on Rotation`):** Enable **AWS KMS Automatic Key Rotation** (annual) on `mrk-v2` and verify `SELECT count(*) FROM cde.tokenised_cards WHERE kms_key_id <> '$NEW_KEY_ARN'` trends steadily toward `0`.
15. **Step 15 (`18–20m` | `Security Lead`):** **ONLY after 100% of rows & S3 objects report `kms_key_id == $NEW_KEY_ARN`**, disable `$OLD_MRK_ID` (do NOT delete until forensic hold clears) so zero legacy ciphertexts can ever be decrypted with the compromised key.
    ```bash
    aws kms disable-key --region ap-south-1 --key-id "$OLD_MRK_ID"
    aws kms disable-key --region ap-south-2 --key-id "$OLD_MRK_ID"
    ```

---

## 7. Communication Protocol

16. **Step 16 (`T+5m` | `Incident Commander`):** Internal Engineering Notification:
    > **Subject:** `[P1-Critical] KMS Key Compromise Containment & Rotation - Incident #{incident_id}.` **Status:** Mitigating. **Impact:** Live payments uninterrupted (`Dual-Key Read/New-Key Write` active). **Actions:** Revoked compromised IAM principal, created `mrk-v2` across `ap-south-1`/`ap-south-2`, background re-encryption running. **IC:** `{name}`.
17. **Step 17 (`T+30m` | `CISO`):** Executive & Legal / Card Network Notification (Visa/Mastercard/RuPay/NPCI if Branch 4 CHD exfiltration confirmed):
    > Coordinate immediate **PAN bin-list assessment** with acquiring banks & card networks for potential card reissuance if raw PAN ciphertext + key material exposure is confirmed.
18. **Step 18 (`<= 6 Hours` CERT-In / RBI; `<= 72 Hours` PCI DSS):** Mandatory Regulatory Notification:
    > **To:** CERT-In (`<= 6h`), RBI DPSS (`<= 6h`), Acquiring Bank / PCI SSC (`<= 72h`). **From:** PaySecure Gateway Private Limited (PPA `{number}`). **Classification:** P1-Security (KMS Key Anomaly). **Remediation:** Compromised sessions revoked, new `mrk-v2` provisioned exclusively in India, 100% zero-downtime re-encryption executed, PFI investigation initiated.

---

## 8. Verification and Validation

19. **Step 19 (`Security Lead`):** Confirm `aws kms describe-key --key-id $OLD_MRK_ID` shows `KeyState: Disabled` in both `ap-south-1` and `ap-south-2`.
20. **Step 20 (`DBA on Rotation`):** Verify `SELECT count(*) FROM cde.tokenised_cards WHERE kms_key_id = '$OLD_MRK_ID'` returns `0`, and `AuroraGlobalDBReplicationLag < 500 ms`.
21. **Step 21 (`Primary On-Call SRE`):** Verify synthetic tokenized card payment passes end-to-end via `https://api.paysecure.in/health/deep` (`200 OK`).

---

## 9. Rollback Procedure

22. **Step 22 (`Security Lead`):** If any legacy S3 archive or batch job fails decryption after disabling `$OLD_MRK_ID`, **do not delete `$OLD_MRK_ID`**—temporarily re-enable `$OLD_MRK_ID` solely for a dedicated isolated `reencrypt-worker` IAM role (`SourceIp = VPC Endpoint`), re-encrypt the missed object to `$NEW_KEY_ARN`, and re-disable `$OLD_MRK_ID` immediately.
23. **Step 23 (`Primary On-Call SRE`):** If `tokenisation-service` pods fail KMS auth after alias cutover, roll back `ENCRYPT_KMS_KEY_ID` config only while preserving strict `aws:SourceVpce` lockdown policy.

---

## 10. Post-Incident Review

24. **Step 24 (`CISO`):** Engage PCI Forensic Investigator (PFI) per PCI DSS Req 12.10 if CHD exposure cannot be definitively ruled out.
25. **Step 25 (`Security Lead`):** Preserve CloudTrail, GuardDuty, and KMS access logs in S3 Object Lock for 10 years.
26. **Step 26 (`Platform SRE`):** Implement **AWS KMS Grant Constraints** + **IAM Access Analyzer** continuous alerts on all CDE CMKs.
27. **Step 27 (`Security Lead`):** Conduct 5-Whys RCA on credential/IAM leakage vector.
28. **Step 28 (`Compliance Head`):** Track 72-hour PCI DSS card-network notification & closure evidence.
29. **Step 29 (`Compliance Head`):** Submit final CERT-In and RBI DPSS closure report.
30. **Step 30 (`SRE + Security`):** Schedule unannounced KMS rotation drill in Month 7 DR calendar.
