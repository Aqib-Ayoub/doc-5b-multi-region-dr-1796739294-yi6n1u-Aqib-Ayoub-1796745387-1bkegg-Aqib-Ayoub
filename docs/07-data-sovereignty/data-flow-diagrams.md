# Data Sovereignty & Failover Network Flow Diagrams

> **Purpose:** Visual cryptographic and network-path proof for RBI, NPCI, and PCI DSS v4.0 auditors demonstrating that **100% of Cardholder Data (CHD), Transaction Data, and Merchant Data remains strictly inside India** during normal operation, cross-region replication, and regional failover.

---

## 1. India-Only Sovereign Boundary & Replication Paths

```mermaid
flowchart TB
    subgraph INDIA["SOVEREIGN INDIA BOUNDARY (AWS Organizations SCP Enforced)"]
        direction LR
        subgraph MUM["ap-south-1 (Mumbai) — Primary"]
            ALB1["ALB + WAF (TLS 1.3)"]
            CDE1["paysecure-cde Namespace<br/>tokenisation-service"]
            AUR1["Aurora Writer (AES-256 KMS MRK)<br/>CHD Token Vault + Tx Ledger"]
            DDB1["DynamoDB Global (Idempotency)"]
            MSK1["MSK Kafka + S3 WORM"]
        end

        subgraph HYD["ap-south-2 (Hyderabad) — Hot-Standby DR"]
            ALB2["ALB + WAF (TLS 1.3)"]
            CDE2["paysecure-cde Namespace<br/>tokenisation-service"]
            AUR2["Aurora DR Replica (AES-256 KMS MRK)<br/>Promotes on Failover"]
            DDB2["DynamoDB Global (Multi-Active)"]
            MSK2["MSK DR + S3 WORM CRR"]
        end

        MUM <-->|"AWS Intra-India Private Backbone<br/>TLS 1.3 | 15-25ms RTT | Zero Public Internet"| HYD
    end

    subgraph OUTSIDE["Outside India (Non-Payment / Static Only)"]
        R53["Route 53 Global DNS<br/>(IP Resolution + /health/deep ONLY — Zero Payload)"]
        SGP["ap-southeast-1 (Singapore)<br/>Static status.paysecure.in + PII-Redacted Telemetry ONLY"]
    end

    Merchants["45,000 Indian Merchants & UPI/Card Users"] -->|"DNS Query Only"| R53
    Merchants -->|"HTTPS TLS 1.3 Payment Payload"| ALB1
    Merchants -.->|"Failover (< 3m15s)"| ALB2
    MUM -.->|"PII-Redacted Metrics Only"| SGP
```

---

## 2. Cardholder Data (CHD) Lifecycle Inside `paysecure-cde`

```mermaid
sequenceDiagram
    autonumber
    actor Customer as Cardholder / Merchant Checkout
    participant ALB as ALB (ap-south-1 / ap-south-2)
    participant API as payment-api (ns: paysecure)
    participant CDE as tokenisation-service (ns: paysecure-cde)
    participant KMS as AWS KMS MRK (India-Only Policy)
    participant Vault as Aurora CDE Schema (AES-256)

    Customer->>ALB: POST /v1/cards/pay (PAN, CVV over TLS 1.3)
    ALB->>API: Forward over TLS 1.3
    API->>CDE: gRPC / mTLS :8443 (NetworkPolicy: paysecure -> paysecure-cde ONLY)
    Note over CDE: CVV held in volatile RAM only; NEVER persisted or logged
    CDE->>KMS: GenerateDataKey / Encrypt via PrivateLink (mrk-* India-locked)
    KMS-->>CDE: Envelope DEK
    CDE->>Vault: Store AES-256 Encrypted PAN + token_id (PG TLS :5432)
    CDE-->>API: Return token_id + masked last4
    Note over API,Vault: Downstream MSK/DynamoDB/Logs receive token_id ONLY (Zero CHD)
```
