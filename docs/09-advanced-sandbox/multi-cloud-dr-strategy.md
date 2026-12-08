# Multi-Cloud DR Strategy Analysis: AWS + GCP (`docs/09-advanced-sandbox/`)

> **Sandbox Topic (+30 Bonus):** Architectural, Compliance, Operational, and Financial Evaluation of Adding **Google Cloud Platform (`asia-south1` Mumbai & `asia-south2` Delhi)** as a Cloud-Provider-Independent DR Tier alongside AWS (`ap-south-1` & `ap-south-2`).

---

## 1. Strategic Drivers for Multi-Cloud DR

While AWS has never suffered a simultaneous outage across both Indian regions, a **Multi-Cloud DR tier (AWS → GCP India)** protects PaySecure against rare **single-cloud-provider correlated failures**:
1. **AWS Global Control-Plane / IAM Outage:** An AWS-wide `sts`/`iam` authentication failure paralyzing `ap-south-1` and `ap-south-2` simultaneously.
2. **Account-Level Lockout / Billing Dispute / Targeted Ransomware on AWS Root Account.**
3. **Future RBI Systemic Concentration Mandate:** Potential regulatory directive requiring critical Payment Aggregators to eliminate single-hyperscaler dependency.
4. **India Data Sovereignty Preserved:** GCP operates two full Indian regions—**`asia-south1` (Mumbai)** and **`asia-south2` (Delhi)**—keeping 100% of CHD and payment data strictly inside India!

---

## 2. Comprehensive 16-Service AWS ↔ GCP Mapping Table

| # | Architecture Layer | AWS Primary (`ap-south-1` / `ap-south-2`) | GCP Equivalent (`asia-south1` Mumbai / `asia-south2` Delhi) | Cross-Cloud Migration / Sync Considerations |
|---|---|---|---|---|
| 1 | **Kubernetes Compute** | Amazon EKS (v1.31) | **Google Kubernetes Engine (GKE)** | High portability (identical Kubernetes YAML/Helm/Istio manifests) |
| 2 | **Relational Database** | Aurora PostgreSQL 15.4 Global DB | **Cloud SQL for PostgreSQL** or **AlloyDB for PostgreSQL** | Cannot use Aurora proprietary storage sync; requires **Debezium/DMS logical CDC** (`+15–30s` lag) |
| 3 | **Idempotency NoSQL** | Amazon DynamoDB Global Tables | **Cloud Firestore (Datastore Mode)** or **Cloud Bigtable** | Incompatible APIs; requires **abstraction SDK + dual-write/Kafka CDC** |
| 4 | **Distributed Cache** | ElastiCache Redis Global Datastore | **Memorystore for Redis Cluster** | Standard Redis protocol compatible; sync via custom dual-publish or CDC |
| 5 | **Event Streaming** | Amazon MSK (Apache Kafka) | **Google Cloud Managed Service for Apache Kafka** (or Confluent/PubSub) | Standard Kafka protocol; replicate via **MirrorMaker 2** over Interconnect |
| 6 | **Object Storage** | Amazon S3 + CRR + S3 RTC | **Cloud Storage (GCS)** Dual-Region (`asia-south1`/`asia-south2`) | Sync via **Storage Transfer Service** (`15–60 min` batch sync) |
| 7 | **Load Balancing & Ingress** | AWS ALB + AWS WAFv2 | **Cloud Load Balancing (Global External ALB) + Cloud Armor** | WAF rules require Terraform translation (AWS WAF JSON → Cloud Armor CEL) |
| 8 | **DDoS Protection** | AWS Shield Advanced | **Google Cloud Armor Managed Protection Plus** | Equivalent L3/L4/L7 volumetric mitigation |
| 9 | **DNS Routing** | Amazon Route 53 (Failover) | **Cloudflare DNS / NS1** (cloud-neutral authoritative DNS) | Must replace Route 53 as single-cloud DNS anchor |
| 10 | **Encryption KMS** | AWS KMS Multi-Region Keys | **Cloud KMS (EKM / Software HSM in India)** | **Zero shared key material** across clouds—requires re-encryption or **external KMIP/HSM (Thales CipherTrust)** |
| 11 | **Secrets Management** | AWS Secrets Manager | **Secret Manager (GCP)** or **HashiCorp Vault Enterprise** | HashiCorp Vault recommended as cloud-neutral source of truth |
| 12 | **Private Interconnect** | AWS Direct Connect + TGW | **Cloud Interconnect + Cloud Router** (via Equinix/Megaport Mumbai) | Dedicated 10 Gbps cross-cloud encrypted tunnel (`~2–5 ms` intra-Mumbai RTT!) |
| 13 | **Connection Proxy** | Amazon RDS Proxy | **PgBouncer / AlloyDB Auth Proxy** | Containerized PgBouncer in GKE provides parity |
| 14 | **CI/CD & Registry** | Amazon ECR + ArgoCD | **Artifact Registry + ArgoCD** | Push signed containers simultaneously to ECR and GCP Artifact Registry |
| 15 | **Observability** | CloudWatch + Prometheus/Grafana | **Cloud Monitoring + Managed Prometheus/Grafana** | Grafana + OpenTelemetry portable across both clouds |
| 16 | **Audit & SIEM** | CloudTrail + GuardDuty + ELK | **Cloud Audit Logs + Security Command Center + ELK** | Normalized schema shipped to shared SIEM |

---

## 3. Data Migration, Latency & Operational Complexity Assessment

* **Cross-Cloud Data Replication Pipeline:** Because proprietary AWS replication (Aurora storage shipping, DynamoDB Global Tables) cannot cross into GCP, a multi-cloud tier requires **Kafka + Debezium CDC (Change Data Capture)** streaming PostgreSQL WAL & DynamoDB Streams over a redundant **10 Gbps Equinix/Megaport Direct Connect ↔ Cloud Interconnect** link (`ap-south-1` Mumbai ↔ `asia-south1` Mumbai: `2–4 ms` RTT; or `asia-south2` Delhi: `20–28 ms` RTT).
* **Cryptographic Hurdle (Major Complexity):** AWS KMS cannot export CMK key material to GCP Cloud KMS. Enabling seamless card token decryption in GCP requires migrating PaySecure's CDE envelope keys to an **External Key Manager / Cloud-Agnostic HSM** (e.g., HashiCorp Vault + Thales Luna Cloud HSM in Mumbai/Delhi).
* **Operational Complexity (8-Engineer Reality Check):** Maintaining IaC parity, IAM policies, WAF rules, and PostgreSQL CDC lag across **two hyperscalers** increases platform engineering toil by **~2.5x** (`~50–65 hrs/week`), requiring **16–18 specialized engineers** (dual AWS + GCP certifications).

---

## 4. Cost Comparison & Final Recommendation

| Architecture Option | Annual Spend (INR Cr) | Multiplier | RTO | Team Required |
|---|---|---|---|---|
| AWS Hot-Standby (`ap-south-1` → `ap-south-2`) **[Recommended 2026]** | **₹11.12 Cr** | **1.39x** | `3m 15s` | **8 Platform Engineers** |
| AWS Active-Active (`ap-south-1` ↔ `ap-south-2`) **[Phase-2 2027]** | **₹15.36 Cr** | **1.92x** | `< 15s` | **14 Platform Engineers** |
| **Multi-Cloud Cold/Warm DR (AWS `ap-south-1` + GCP `asia-south2` Pilot)** | **₹16.40 Cr** | **2.05x** | `15–45m` | **15 Engineers** |
| **Multi-Cloud Hot-Standby (AWS + GCP Full Parity + Interconnect + Vault HSM)** | **₹21.20 Cr** | **2.65x** | `< 5m` | **18 Engineers** |

**Recommendation:** **Defer Multi-Cloud DR for Q3 2026.** At ₹21.20 Cr/yr (`2.65x`), full multi-cloud DR exceeds PaySecure's `1.40x` budget by ₹10 Cr/yr and overwhelms an 8-person team. Instead, achieve **100% portable IaC readiness** in 2026 (Kubernetes + OpenTelemetry + Terraform modules + externalized Kafka events) and adopt **AWS + GCP Warm Pilot Light (`asia-south2` Delhi)** only if PaySecure crosses **₹2,500 Cr/day GMV** or receives an explicit RBI multi-cloud regulatory mandate.
