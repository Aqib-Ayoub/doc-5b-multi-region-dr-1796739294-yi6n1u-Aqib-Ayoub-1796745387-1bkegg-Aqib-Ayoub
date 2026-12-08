#!/usr/bin/env bash
set -euo pipefail

# PaySecure Gateway — Aurora Global Database Failover / Detach-Promote Helper
# Supports both planned RPO=0 switchover and unplanned emergency detach+promote.

GLOBAL_CLUSTER_ID="${GLOBAL_CLUSTER_ID:-paysecure-global}"
TARGET_REGION="${TARGET_REGION:-ap-south-2}"
TARGET_CLUSTER_ID="${TARGET_CLUSTER_ID:-paysecure-secondary}"
ACCOUNT_ID="${AWS_ACCOUNT_ID:-123456789012}"
MODE="${1:-unplanned}" # planned | unplanned

TARGET_ARN="arn:aws:rds:${TARGET_REGION}:${ACCOUNT_ID}:cluster:${TARGET_CLUSTER_ID}"

echo "[$(date -u +%FT%TZ)] Starting Aurora Global DB failover (mode=${MODE}, target=${TARGET_ARN})"

if [[ "${MODE}" == "planned" ]]; then
  aws rds switchover-global-cluster \
    --region "${TARGET_REGION}" \
    --global-cluster-identifier "${GLOBAL_CLUSTER_ID}" \
    --target-db-cluster-identifier "${TARGET_ARN}"
else
  echo "[$(date -u +%FT%TZ)] Detaching ${TARGET_CLUSTER_ID} from dead primary global cluster..."
  aws rds remove-from-global-cluster \
    --region "${TARGET_REGION}" \
    --global-cluster-identifier "${GLOBAL_CLUSTER_ID}" \
    --db-cluster-identifier "${TARGET_ARN}" || true

  echo "[$(date -u +%FT%TZ)] Promoting ${TARGET_CLUSTER_ID} to standalone writer..."
  aws rds promote-read-replica-db-cluster \
    --region "${TARGET_REGION}" \
    --db-cluster-identifier "${TARGET_CLUSTER_ID}"
fi

echo "[$(date -u +%FT%TZ)] Waiting for ${TARGET_CLUSTER_ID} to become available..."
aws rds wait db-cluster-available --region "${TARGET_REGION}" --db-cluster-identifier "${TARGET_CLUSTER_ID}"
echo "[$(date -u +%FT%TZ)] Aurora promotion complete."
