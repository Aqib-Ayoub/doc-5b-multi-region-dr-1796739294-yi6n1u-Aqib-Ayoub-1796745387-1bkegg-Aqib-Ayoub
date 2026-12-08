# Data Replication Sequence Diagrams (Mermaid)

> **Deliverable 3 Visuals:** Complete write-path, read-path, failover write/read paths, failback reconciliation, and component-specific replication flows in GitHub-native Mermaid syntax.

---

## 1. Normal Write-Path (Primary Region `ap-south-1`)

```mermaid
sequenceDiagram
    autonumber
    actor Merchant as Merchant Client (45k)
    participant R53 as Route 53 (TTL 30s)
    participant API as payment-api (ap-south-1)
    participant CDE as tokenisation-service (CDE)
    participant Redis as ElastiCache Primary (ap-south-1)
    participant DDB as DynamoDB Global (ap-south-1)
    participant TXP as transaction-processor
    participant AuroraP as Aurora Primary (ap-south-1)
    participant MSKP as MSK Primary (ap-south-1)
    participant DR as ap-south-2 Replicas (Async)

    Merchant->>R53: Resolve api.paysecure.in
    R53-->>Merchant: ap-south-1 ALB IP
    Merchant->>API: POST /v1/payments (Idempotency-Key, TLS 1.3)
    API->>Redis: Check merchant rate-limit & config (<1ms)
    API->>CDE: Detokenise/Tokenise PAN (Istio mTLS :8443)
    CDE-->>API: token_id
    API->>TXP: Process Payment (gRPC mTLS)
    TXP->>DDB: Conditional PutItem (INITIATED, <5ms)
    Note over TXP,AuroraP: Synchronous 3-AZ quorum inside Mumbai (<2ms)
    TXP->>AuroraP: BEGIN -> INSERT tx (PENDING) -> COMMIT
    TXP->>MSKP: Produce tx.initiated event (acks=all local)
    TXP-->>Merchant: 200 OK (P99 = 180ms, 0ms cross-region wait)

    par Asynchronous Cross-Region Replication (<1s - 10s)
        AuroraP-->>DR: Aurora Storage WAL Ship (<1s, 15-25ms RTT)
        DDB-->>DR: DynamoDB Global Table Sync (<1s)
        Redis-->>DR: ElastiCache Global Datastore Sync (<2s)
        MSKP-->>DR: MSK Replicator Topic + Offset Sync (2-10s)
    end
```

---

## 2. Normal Read-Path (Both Regions)

```mermaid
sequenceDiagram
    autonumber
    actor Portal as Merchant Portal / Analytics
    actor Retry as Merchant Retry / Status Query
    participant API1 as payment-api (ap-south-1)
    participant AuroraR1 as Aurora Reader (ap-south-1b/c)
    participant Redis1 as ElastiCache (ap-south-1)
    participant DDB2 as DynamoDB Replica (ap-south-2)
    participant AuroraR2 as Aurora Standby Reader (ap-south-2)

    Note over Portal,AuroraR1: Primary Region Read (Hot Lookups + Merchant Portal)
    Portal->>API1: GET /v1/transactions?merchant_id=M1042
    API1->>Redis1: Check hot cache (<1ms)
    alt Cache Miss
        API1->>AuroraR1: SELECT from Read Replica (<4ms, strong/ms lag)
        AuroraR1-->>API1: Transaction rows
        API1-->>Redis1: Populate cache (TTL 60s)
    end
    API1-->>Portal: 200 OK

    Note over Retry,AuroraR2: Secondary Region Local Read (DR Validation / Active-Active Read)
    Retry->>DDB2: GetItem(MERCHANT#M1042#IDEM#uuid) (<5ms local)
    DDB2-->>Retry: Replicated state (<1s lag)
    Retry->>AuroraR2: Read-only audit/reporting query (<5ms local)
    AuroraR2-->>Retry: Storage-replicated snapshot (<1s lag)
```

---

## 3. Failover Write-Path (`ap-south-2` Promoted After `ap-south-1` Outage)

```mermaid
sequenceDiagram
    autonumber
    actor Merchant as Merchant Client
    participant R53 as Route 53 + Step Functions
    participant API2 as payment-api (ap-south-2)
    participant DDB2 as DynamoDB Global (ap-south-2)
    participant NPCI as NPCI UPI / Acquirer Switch
    participant Aurora2 as Aurora Promoted Writer (ap-south-2)
    participant Redis2 as ElastiCache Promoted (ap-south-2)
    participant MSK2 as MSK DR Promoted (ap-south-2)

    Note over R53,MSK2: T+30s..T+90s Parallel Promotion Completed in ap-south-2
    R53-->>Merchant: api.paysecure.in -> ap-south-2 ALB (TTL 30s)
    Merchant->>API2: Retry POST /v1/payments (Same Idempotency-Key)
    API2->>Redis2: Check rate limit (Promoted Primary)
    API2->>DDB2: GetItem(Idempotency-Key)
    alt Key Already CAPTURED in Mumbai (<1s sync succeeded)
        DDB2-->>API2: STATE = CAPTURED + Receipt
        API2-->>Merchant: 200 OK (Idempotent Cached Receipt - Zero Double Debit)
    else Key DISPATCHED_TO_RAIL (In-flight crash)
        DDB2-->>API2: STATE = DISPATCHED_TO_RAIL
        API2->>NPCI: ReqChkTxn (Status Check via ap-south-2 TGW VPN)
        NPCI-->>API2: Authoritative Bank Status (SUCCESS/FAIL)
        API2->>Aurora2: Upsert reconciled tx record
        API2->>DDB2: Update STATE = CAPTURED/FAILED
        API2-->>Merchant: Authoritative 200 OK / 402 Failed
    else New Transaction (Not Seen Before)
        API2->>DDB2: Conditional PutItem (INITIATED)
        API2->>NPCI: ReqPay via ap-south-2 VPN
        NPCI-->>API2: RespPay SUCCESS
        API2->>Aurora2: COMMIT to Promoted Writer (local 3-AZ quorum)
        API2->>MSK2: Produce tx.completed to ap-south-2 MSK
        API2-->>Merchant: 200 OK (P99 ~188ms)
    end
```

---

## 4. Failover Read-Path (`ap-south-2` Serving Post-Failover)

```mermaid
sequenceDiagram
    autonumber
    actor Merchant as Merchant / Reconciliation Portal
    participant ALB2 as ALB + WAF (ap-south-2)
    participant Portal2 as merchant-portal / recon-worker (ap-south-2)
    participant Redis2 as ElastiCache Promoted (ap-south-2)
    participant Aurora2 as Aurora Promoted Cluster (ap-south-2)
    participant S3DR as S3 Replicated Bucket (ap-south-2)

    Merchant->>ALB2: GET /v1/settlements/latest
    ALB2->>Portal2: Forward over TLS 1.3 / Istio mTLS
    Portal2->>Redis2: Query cached merchant dashboard metrics
    alt Cache Cold or Miss
        Portal2->>Aurora2: Read from Promoted Cluster (RDS Proxy)
        Aurora2-->>Portal2: Replicated ledger + post-failover writes
        Portal2-->>Redis2: Warm cache
    end
    Portal2->>S3DR: Fetch T+0 Settlement CSV (Replicated via S3 RTC)
    S3DR-->>Portal2: Encrypted Object (decrypted via KMS MRK ap-south-2)
    Portal2-->>Merchant: 200 OK (Complete Continuous History)
```

---

## 5. Data Reconciliation After Failback (`ap-south-1` Recovery)

```mermaid
sequenceDiagram
    autonumber
    participant Ops as Platform SRE / Reconciliation Job
    participant NPCI as NPCI / Bank Settlement Files (S3)
    participant Aurora2 as Authoritative Writer (ap-south-2)
    participant Aurora1 as Recovered Cluster (ap-south-1)
    participant MSK2 as MSK (ap-south-2)
    participant MSK1 as MSK (ap-south-1)
    participant R53 as Route 53 (Weighted Shift)

    Note over Ops,Aurora1: Phase 1: Re-attach ap-south-1 as Secondary (No Stale Overwrite!)
    Ops->>Aurora1: Rebuild/Attach as Read Replica of ap-south-2 Global DB
    Aurora2-->>Aurora1: Catch-up storage WAL replication until Lag = 0ms

    Note over Ops,NPCI: Phase 2: Reconcile <5s Unreplicated Tail Window from Crash
    Ops->>NPCI: Ingest NPCI / Acquirer T+0 Clearing File
    Ops->>Aurora2: Diff Clearing File vs Aurora2 Ledger (find orphaned Mumbai <5s tail)
    Aurora2-->>Ops: Missing tail tx list (if any)
    Ops->>Aurora2: Insert reconciled tail tx with status=RECONCILED_FAILOVER

    Note over Ops,MSK1: Phase 3: Reverse MSK & Verify Parity
    MSK2-->>MSK1: Reverse MSK Replicator (ap-south-2 -> ap-south-1)
    Ops->>Aurora1: Compare COUNT(*) & SUM(amount) vs Aurora2 (Checksum == 0 diff)

    Note over Ops,R53: Phase 4: Planned Zero-Downtime Switchback (Sunday 03:00 IST)
    Ops->>Aurora2: aws rds failover-global-cluster -> ap-south-1
    Ops->>R53: Weighted canary shift (10% -> 50% -> 100% ap-south-1)
```

---

## 6. Component-Specific Replication Sequence Summary (ElastiCache, MSK, S3)

```mermaid
sequenceDiagram
    autonumber
    participant App1 as PaySecure Services (ap-south-1)
    participant RedisP as ElastiCache Primary (ap-south-1)
    participant RedisS as ElastiCache Secondary (ap-south-2)
    participant MSKP as MSK Primary (ap-south-1)
    participant MSKRep as MSK Replicator
    participant MSKS as MSK DR (ap-south-2)
    participant S3P as S3 Primary (ap-south-1)
    participant S3S as S3 DR + WORM (ap-south-2)

    App1->>RedisP: SET merchant:M1042:config (Sync local)
    RedisP-->>RedisS: Global Datastore Async (<2s)
    Note right of RedisS: Read-only until promoted

    App1->>MSKP: Produce audit & settlement events (50k/s peak)
    MSKP->>MSKRep: Pull topic batches + consumer offsets
    MSKRep->>MSKS: Replicate to ap-south-2 (2-10s lag)

    App1->>S3P: PutObject settlement-batch.csv (SSE-KMS MRK)
    S3P-->>S3S: S3 CRR with S3 RTC (99.9% SLA <= 15m)
```
