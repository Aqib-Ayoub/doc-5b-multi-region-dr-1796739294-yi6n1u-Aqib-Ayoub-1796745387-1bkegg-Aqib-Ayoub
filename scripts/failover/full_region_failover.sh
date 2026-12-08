#!/usr/bin/env bash
set -euo pipefail

# PaySecure Gateway — Parallel Full-Region Failover Orchestrator (RB-01)
# Executes Aurora promotion, ElastiCache promotion, EKS warm scale-up, and Route 53 cutover in parallel.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DR_REGION="ap-south-2"

echo "[$(date -u +%FT%TZ)] Checking /paysecure/dr/failover-suppressed guard..."
SUPPRESSED=$(aws ssm get-parameter --region "${DR_REGION}" --name /paysecure/dr/failover-suppressed --query 'Parameter.Value' --output text 2>/dev/null || echo "false")
if [[ "${SUPPRESSED}" == "true" ]]; then
  echo "ABORT: Failover suppressed (network partition guard RB-05 active). Clear SSM lock with IC approval before proceeding." >&2
  exit 2
fi

echo "[$(date -u +%FT%TZ)] Launching parallel promotion tasks..."
"${SCRIPT_DIR}/aurora_failover.sh" unplanned &
PID_AURORA=$!

aws elasticache failover-global-replication-group \
  --region "${DR_REGION}" \
  --global-replication-group-id paysecure-global-redis \
  --primary-region "${DR_REGION}" \
  --primary-replication-group-id paysecure-redis-dr &
PID_REDIS=$!

kubectl --context paysecure-dr -n paysecure scale deployment payment-api --replicas=18 &
PID_EKS=$!

wait "${PID_AURORA}" "${PID_REDIS}" "${PID_EKS}"

echo "[$(date -u +%FT%TZ)] Cutting over Route 53 DNS to ${DR_REGION}..."
"${SCRIPT_DIR}/route53_failover.sh" "${DR_REGION}"

echo "[$(date -u +%FT%TZ)] Full region failover to ${DR_REGION} complete."
