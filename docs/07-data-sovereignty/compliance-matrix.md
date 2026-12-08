# Data Sovereignty & Regulatory Compliance Mapping

> **Deliverable 7:** Comprehensive Regulatory Clause Mapping across **RBI Master Directions**, **RBI Data Localisation Circular**, **PCI DSS v4.0/v4.0.1**, **NPCI UPI Technical Standards**, **SEBI Technology Risk Management**, **IT Act 2000 (Section 43A)**, and **DPDP Act 2023**, covering all **6 Data Classification Categories** from Section A3.6.

---

## 1. Data Classification & Residency Matrix (All 6 Categories)

| # | Data Category | Examples in PaySecure | AWS Storage & Replication Services | Residency & Replication Scope | Encryption & Key Management | Primary Regulatory Clauses |
|---|---|---|---|---|---|---|
| **1** | **Cardholder Data (CHD)** | Tokenised PANs, transient CVV (RAM only), card expiry dates | Aurora PostgreSQL (`paysecure-cde` schema), `tokenisation-service` volatile memory | **India Only (`ap-south-1` ↔ `ap-south-2` exclusively).** Zero transit or backup in Singapore or non-Indian regions. | **AES-256** at rest via **AWS KMS Multi-Region Key (`mrk-*`)** locked to India; **TLS 1.3** + Istio mTLS `:8443` in transit; CVV never written to disk/logs. | **RBI Data Localisation (2018)**; **PCI DSS v4.0 Req 1.3, 3.3.1, 3.5.1, 3.6.1, 4.2.1**; **IT Act Sec 43A** |
| **2** | **Transaction Data** | Transaction IDs, UPI RRNs/UTRs, amounts, timestamps, payment statuses, idempotency keys | Aurora PostgreSQL (`transactions`), DynamoDB Global Tables, MSK (`tx-events`), S3 Settlement Buckets | **India Only (`ap-south-1` ↔ `ap-south-2` exclusively).** | **AES-256** at rest (SSE-KMS `mrk-*`); **TLS 1.3** across PrivateLink & AWS intra-India backbone. | **RBI Data Localisation (2018)**; **RBI Master Direction on PA/PG**; **NPCI UPI Tech Standards**; **IT Act Sec 43A** |
| **3** | **Merchant Data** | Merchant profiles, KYC docs, settlement configs, IFSC & bank account numbers | Aurora PostgreSQL (`merchants`), ElastiCache Redis (masked config cache), S3 KYC Vault | **India Only (`ap-south-1` ↔ `ap-south-2` exclusively).** | **AES-256** at rest + **application-level envelope encryption** for bank account numbers; TLS 1.3 + Redis AUTH. | **RBI Data Localisation (2018)**; **RBI KYC/PA Master Direction**; **DPDP Act 2023**; **IT Act Sec 43A** |
| **4** | **Operational Data** | Infrastructure metrics, Prometheus series, Jaeger spans, health checks, redacted app logs | Prometheus (`ap-south-1`/`ap-south-2`), ELK Stack, CloudWatch Logs; optional redacted mirror to `ap-southeast-1` | **India Primary (`ap-south-1` + `ap-south-2`);** PII-redacted telemetry mirror in `ap-southeast-1` (Singapore) acceptable for tertiary monitoring witness. | **AES-256** at rest; automated FluentBit/Logstash **PAN/UPI-VPA/phone regex redaction** before log emission; TLS 1.3. | **PCI DSS v4.0 Req 10.2–10.5** (audit logs); **RBI Master Direction** (6h cyber reporting) |
| **5** | **Configuration Data** | Feature flags, WAF rules, routing weights, rate-limit thresholds, IaC state | AWS Parameter Store, Terraform S3 state (`ap-south-1` + `ap-south-2` CRR), GitHub/ArgoCD | **All Regions (No PII/CHD).** Replicated across India + Singapore static fallback status page. | Encrypted at rest (SSE-KMS) & in transit (TLS 1.3); zero customer/card secrets in Git or Terraform state (Secrets Manager refs only). | **PCI DSS v4.0 Req 2.2 & 6.5** (secure config & change management) |
| **6** | **Analytics Data** | Aggregated hourly TPS, payment method success %, anonymised merchant volume trends | S3 Analytics Lake (`ap-south-1` + `ap-south-2`), Grafana Executive Dashboards | **All Regions (Strictly Anonymised).** Irreversibly aggregated (`k-anonymity >= 50`, zero `tx_id`/`merchant_id`/VPA). | Irreversible SHA-256/bucketed aggregation verified quarterly by **Data Protection Officer (DPO)**; SSE-KMS at rest. | **DPDP Act 2023** (anonymised data exemption); **IT Act Sec 43A** |

---

## 2. Architecture-to-Regulation Traceability Matrix

| Architectural Control | RBI Master Direction on Payment Systems / PA-PG | RBI Data Localisation Circular (2018 / 2019 FAQ) | PCI DSS v4.0 / v4.0.1 | NPCI UPI Technical Standards | SEBI Tech Risk / CERT-In / IT Act 2000 |
|---|---|---|---|---|---|
| **Dual-India Multi-Region DR (`ap-south-1` ↔ `ap-south-2`)** | Mandatory geographically separated DR site (Sec 34 / PA-PG BCP); RTO < 4h, near-zero RPO | 100% end-to-end payment data stored exclusively within India | Req **12.10.1** (IRP & recovery procedures in BCP) | **99.95%+** participant uptime; automated failover **< 5 min** | SEBI half-yearly DR drill; **IT Act Sec 43A** reasonable security |
| **AWS Organizations SCP (`DenyNonIndiaRegions`)** | Enforces sovereign residency guarantee programmatically | Zero foreign storage of Indian payment data (hard IAM guard) | Req **3.1 / 3.5** (data retention & storage boundary) | N/A | **DPDP Act 2023** cross-border transfer restriction compliance |
| **CDE Network Segmentation (`paysecure-cde` + NetworkPolicy)** | Defers to PCI DSS Level 1 mandate for PAs | Isolates CHD schemas from non-CDE operational datasets | Req **1.2 & 1.3** (restrict inbound/outbound traffic to CDE) | N/A | **IT Act Sec 43A** sensitivity classification |
| **AWS KMS Multi-Region Keys (`mrk-*`) + 90d Secrets Rotation** | Strong cryptographic key custody & rotation | Keys restricted to `ap-south-1` and `ap-south-2` IAM conditions | Req **3.5.1, 3.6.1, 8.3** (key lifecycle & access controls) | Data confidentiality mandate | **IT Act Sec 43A** cryptographic standard |
| **TLS 1.3 + Istio Strict mTLS + AWS PrivateLink** | Secure end-to-end transmission across open & private links | Prevents cross-border internet routing during replication | Req **4.2.1** (strong cryptography over open/public networks) | Secure UPI API channel | **IT Act Sec 43A** |
| **Quarterly Full Drills + Monthly Component + CDE Compromise Tabletop** | Mandatory periodic DR testing & board reporting | Verifies failover preserves India-only residency | Req **12.10.2** (annual IRP security test within 90-day audit window) | Periodic UPI switchover testing | SEBI semi-annual DR drill + **CERT-In 6-hour incident reporting** |
| **Immutable Audit Logs (`S3 Object Lock` + CloudTrail + `audit-logger`)** | Transaction & system audit trail retention (5–10 years) | Audit trails stored natively in India (`ap-south-1`/`ap-south-2`) | Req **10.2–10.7** (tamper-evident audit logs, 1yr retention) | UPI dispute & audit trail | **CERT-In** 180-day log retention in India |

---

## 3. Resolving the Singapore Tertiary Option & Route 53 Global Control Plane for Auditors

1. **Why Singapore (`ap-southeast-1`) Never Violates RBI Localisation:**
   Per Section A3.6 (`docs/deliberate-errors-found.md` SEC-05), PaySecure explicitly prohibits replicating CHD, Transaction Data, or Merchant Data to Singapore—even temporarily. Only the static `status.paysecure.in` advisory page and PII-redacted synthetic probe metrics touch `ap-southeast-1`.
2. **Proving Route 53 & CloudFront Do Not Store Payment Data:**
   Amazon Route 53 is a global control-plane service (`us-east-1` API endpoint), but DNS queries resolve only hostnames (`api.paysecure.in` → ALB IP) and `/health/deep` checks evaluate only a 14-byte static JSON status (`{"status":"UP"}`). Zero transaction payloads, PANs, or customer PII ever traverse Route 53.
3. **Auditor Evidence Package (`S3 Object Lock`):**
   Every week, an automated compliance script exports: (a) AWS Organizations SCP policy JSON, (b) KMS Multi-Region Key replication list (`ap-south-1`, `ap-south-2` only), (c) VPC Flow Logs showing 100% private intra-India replication CIDRs (`10.10.0.0/16` ↔ `10.20.0.0/16`), and (d) signed DR drill reports—providing push-button audit readiness for RBI, NPCI, and PCI DSS QSAs.
