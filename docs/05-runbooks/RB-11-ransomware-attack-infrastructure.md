# RB-11: Ransomware Attack on EKS Worker Nodes & CI/CD Pipeline

> **Containment SLA:** `< 5m` blast-radius isolation | **Recovery SLA:** `< 2–4h` clean immutable rebuild in `ap-south-2` (< 4h RBI ceiling) | **Criticality:** P1-Critical (30 steps)

---

## 1. Scenario Identification

| Attribute | Value |
|---|---|
| **Runbook ID** | `RB-11` |
| **Scenario Name** | Ransomware Encryption of EKS Worker Nodes & CI/CD Pipeline |
| **Category** | `security` |
| **Severity Classification** | `P1 - Critical` |
| **Affected Components** | EKS worker nodes (`ap-south-1`), CI/CD runners & GitOps ArgoCD (`ap-south-1`), potentially ECR container images, Aurora / S3 if lateral pivot occurs |

---

## 2. Detection Mechanism

| Source | Alert Name | Metric / Condition | Threshold |
|---|---|---|---|
| **GuardDuty EKS Runtime** | `Execution:Runtime/MaliciousFile` | Ransomware binary / mass file encryption syscall on EKS node | `>= 1` finding (`P1`) |
| **Prometheus / Node Exporter** | `NodeDiskWriteIOPSSurge` | Anomalous mass file rename/encrypt IOPS on `/var/lib` + CI runner | `> 10x` baseline for `60s` |
| **CloudWatch / S3** | `UnusualEKSOrCICDMutation` | Mass `DeleteObject` / `PutBucketPolicy` / unauthorized ECR push | `>= 1` event (`P1`) |

---

## 3. Impact Assessment

* **Critical Rule:** **NEVER fail over blindly to `ap-south-2` using infected CI/CD pipelines or tainted container images!** Doing so infects the clean DR region via GitOps/replication.
* **Data Protection:** Aurora PostgreSQL, DynamoDB, and S3 Object Lock (`WORM`) backups remain **immune** to node-level file encryption provided database/S3 IAM roles and snapshot deletion are locked down.
* **Regulatory Exposure:** **CERT-In mandatory 6-hour notification**, **RBI Master Direction 6-hour notification**, **PCI DSS v4.0 Req 12.10** (PFI engagement if CDE impacted).

---

## 4. Immediate Response (0–2 Minutes)

### Decision Tree: Blast Radius Containment & Clean-Room Rebuild

```mermaid
flowchart TD
    A["Alert: GuardDuty Ransomware / Mass File Encryption on EKS & CI/CD"] --> B{"Step 2: Has ransomware pivoted to paysecure-cde or Aurora/S3?"}
    B -- "NO (Non-CDE Nodes + CI/CD only)" --> C["Branch 1: Isolate Infected Nodes + Freeze CI/CD + Cut Traffic to Clean ap-south-2"]
    B -- "YES (CDE / Cross-Region Pivot Suspected)" --> D["Branch 2: Full Production Halt (503) + Suspend Replication + Air-Gap Rebuild"]
    C --> E{"Step 6: Verify ap-south-2 ECR Images & EKS Nodes Clean (Zero GuardDuty Findings)?"}
    E -- "YES (Signed Digest Verified, Pre-Incident)" --> F["Promote Clean ap-south-2 with CI/CD Disconnected"]
    E -- "NO (ap-south-2 Also Tainted)" --> G["Branch 3: Clean-Room Terraform Rebuild in Isolated VPC + Restore Pre-Attack PITR"]
    D --> G
```

1. **Step 1 (`0–30s` | `Security Lead`):** **PAUSE ALL CI/CD & ARGO-CD SYNC IMMEDIATELY** so compromised CI runners cannot push tainted images or manifests into `ap-south-2`!
   ```bash
   kubectl --context paysecure-dr -n argocd patch applicationset paysecure-apps \
     --type merge -p '{"spec":{"template":{"spec":{"syncPolicy":null}}}}'
   aws iam put-role-policy --role-name PaySecureCICDRunnerRole --policy-name EmergencyCICDFreeze \
     --policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Deny","Action":"*","Resource":"*"}]}'
   ```
2. **Step 2 (`30–60s` | `Security Lead`):** Suspend **S3 CRR** temporarily ONLY if `ap-south-1` S3 buckets show anomalous object overwrites (S3 Object Lock WORM blocks overwrites automatically, and `delete_marker_replication` is already Disabled).
3. **Step 3 (`60–90s` | `Primary On-Call SRE`):** Network-isolate affected EKS worker nodes in `ap-south-1` by attaching an **Empty Quarantine Security Group** (zero ingress/egress—**do NOT terminate nodes yet** so forensic EBS snapshots remain intact!).
   ```bash
   aws ec2 modify-instance-attribute --region ap-south-1 --instance-id "$INFECTED_EC2_ID" \
     --groups "$QUARANTINE_SG_ID"
   ```
4. **Step 4 (`90–120s` | `Incident Commander`):** Declare `P1-Critical Ransomware Incident`, activate out-of-band War Room (Phone Tree — assume Slack/Corp email could be compromised!), and notify CISO.

---

## 5. Diagnostic Steps (2–5 Minutes — Blast-Radius Assessment)

5. **Step 5 (`2–3m` | `Security Lead`):** Query GuardDuty findings across **both** `ap-south-1` and `ap-south-2` to verify whether `ap-south-2` is 100% clean.
   ```bash
   aws guardduty list-findings --region ap-south-2 --detector-id "$GD_DR_DETECTOR" \
     --finding-criteria '{"Criterion":{"severity":{"Gte":4}}}'
   ```
6. **Step 6 (`3–4m` | `Security Lead`):** Verify ECR image signatures (`cosign` / AWS Signer) and timestamps for all 12 microservices in `ap-south-2` ECR (`confirm 0 image pushes since T_attack - 1h`).
   ```bash
   aws ecr describe-images --region ap-south-2 --repository-name paysecure/payment-api \
     --query 'sort_by(imageDetails,&imagePushedAt)[-5:].[imageTags[0],imageDigest,imagePushedAt]' --output table
   ```
7. **Step 7 (`4–5m` | `DBA on Rotation`):** Verify Aurora PostgreSQL (`paysecure-primary` / `paysecure-secondary`) & DynamoDB integrity (`0` unauthorized schema drops or bulk exports).

---

## 6. Clean Recovery / Rebuild Procedure (5–20+ Minutes)

8. **Step 8 (`5–7m` | `Security Lead`):** Take forensic EBS snapshots of quarantined `ap-south-1` nodes for CERT-In / PFI legal preservation before terminating infected instances.
   ```bash
   aws ec2 create-snapshots --region ap-south-1 --instance-specification InstanceId="$INFECTED_EC2_ID" \
     --tag-specifications 'ResourceType=snapshot,Tags=[{Key=ForensicHold,Value=true}]'
   ```
9. **Step 9 (`7–9m` | `Security Lead`):** Rotate **all** Secrets Manager DB credentials, IAM access keys, GitHub OIDC tokens, and Kubernetes ServiceAccount tokens before bringing traffic onto clean infrastructure.
   ```bash
   aws secretsmanager rotate-secret --region ap-south-2 --secret-id paysecure/prod/aurora-creds
   ```
10. **Step 10 (`9–12m` | `Primary On-Call SRE` | Branch 1 — `ap-south-2` Verified Clean):** Promote `ap-south-2` (`RB-01` Steps 13–18) using **pinned immutable SHA256 image digests verified pre-attack**, with ArgoCD/CI still frozen.
11. **Step 11 (`12–20m+` | `Primary On-Call SRE` | Branch 3 — Dual-Region Taint):** If `ap-south-2` shows any compromise indicator, tear down tainted EKS node groups and provision a **brand-new clean-room VPC + EKS cluster from verified signed Git commit via Terraform** (`configs/terraform/`) + restore Aurora from pre-attack PITR snapshot (`T_attack - 30m`) + S3 Object Lock backups.
12. **Step 12 (`20–30m` | `Primary On-Call SRE`):** Terminate all quarantined `ap-south-1` worker nodes and rebuild `ap-south-1` compute from fresh immutable **AWS Bottlerocket** AMIs (read-only root filesystem).
13. **Step 13 (`30–45m` | `Data Engineer`):** Reconcile transactions from clean pre-attack Aurora PITR + NPCI/Acquirer logs (`RB-02` Step 12) so zero valid payments are lost.

---

## 7. Communication Protocol (Out-of-Band Mandatory!)

14. **Step 14 (`T+5m` | `Incident Commander`):** Out-of-Band Phone/SMS Engineering Alert (never trust potentially compromised internal Slack/email):
    > **Subject:** `[P1-Critical] Ransomware Containment - Incident #{incident_id}.` **Actions:** CI/CD frozen, infected `ap-south-1` nodes quarantined, clean traffic migrating to verified `ap-south-2`. Join out-of-band war bridge `{phone_bridge}`.
15. **Step 15 (`T+15m` | `Merchant Relations`):** Merchant Advisory via out-of-band status portal (`status.paysecure.in` on isolated S3/CloudFront).
16. **Step 16 (`<= 6 Hours` | `CISO`):** Mandatory **CERT-In** (6h) & **RBI DPSS** (6h) ransomware incident report (`CERT-In` mandates strict preservation of forensic images & logs for 180+ days).
17. **Step 17 (`<= 72 Hours` | `Compliance Head`):** PCI DSS Req 12.10 acquirer/card-brand notification if any `paysecure-cde` node was touched.

---

## 8. Verification and Validation

18. **Step 18 (`Security Lead`):** Run Trivy / GuardDuty Malware Scan across 100% of running pods and ECR images in `ap-south-2` (`0` critical/malware findings).
19. **Step 19 (`Primary On-Call SRE`):** Verify `https://api.paysecure.in/health/deep` passes (`200 OK`) and synthetic payments succeed cleanly.
20. **Step 20 (`DBA on Rotation`):** Verify Aurora ledger checksum matches bank clearing balances.

---

## 9. Rollback Procedure

21. **Step 21 (`Security Lead`):** **NEVER roll back to infected `ap-south-1` nodes.** If the clean-room `ap-south-2` deployment fails health checks, roll forward from an earlier verified signed Git tag (`git verify-commit`) and restore from the clean `T_attack - 1h` Aurora snapshot.

---

## 10. Post-Incident Review (Steps 22–30)

22. **Step 22:** Reconstruct initial patient-zero entry vector (CI/CD plugin, compromised SSH/bastion, dependency supply-chain).
23. **Step 23:** Enforce **Immutable Bottlerocket EKS nodes** (`readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`) across all 12 services.
24. **Step 24:** Enforce **Cosign / AWS Signer Admission Controller (Kyverno/OPA)** blocking any unsigned container image from running in EKS.
25. **Step 25:** Isolate CI/CD runners into ephemeral single-use AWS CodeBuild / GitHub OIDC containers with zero persistent disk.
26. **Step 26:** Verify air-gapped AWS Backup Vault Lock (WORM) across all DB & S3 backups.
27. **Step 27:** Conduct full 5-Whys RCA and law-enforcement/CERT-In forensic handover.
28. **Step 28:** Update FMEA-11 controls and threat model.
29. **Step 29:** File final RBI & PCI QSA attestation of clean-room eradication.
30. **Step 30:** Schedule ransomware tabletop in Month 11 chaos drill.
