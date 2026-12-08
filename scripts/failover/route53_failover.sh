#!/usr/bin/env bash
set -euo pipefail

# PaySecure Gateway — Route 53 Manual / Emergency DNS Failover Script
# Usage:
#   ./route53_failover.sh ap-south-2         # Fail over api.paysecure.in -> Hyderabad
#   ./route53_failover.sh ap-south-1         # Restore api.paysecure.in -> Mumbai
#   ./route53_failover.sh --status-only-sgp  # Fail over static status.paysecure.in -> Singapore CloudFront (NO CHD!)

HOSTED_ZONE_ID="${HOSTED_ZONE_ID:-Z0123456789PAYSECURE}"
TARGET_ARG="${1:-ap-south-2}"

if [[ "${TARGET_ARG}" == "--status-only-sgp" ]]; then
  CHANGE_BATCH=$(cat <<'EOF'
{
  "Comment": "Emergency static status.paysecure.in advisory failover to Singapore CloudFront (zero CHD)",
  "Changes": [
    {
      "Action": "UPSERT",
      "ResourceRecordSet": {
        "Name": "status.paysecure.in.",
        "Type": "A",
        "AliasTarget": {
          "HostedZoneId": "Z2FDTNDATAQYW2",
          "DNSName": "d111111abcdef8.cloudfront.net.",
          "EvaluateTargetHealth": false
        }
      }
    }
  ]
}
EOF
)
  echo "[$(date -u +%FT%TZ)] Switching static status.paysecure.in -> CloudFront advisory (zero CHD)"
  CHANGE_ID=$(aws route53 change-resource-record-sets \
    --hosted-zone-id "${HOSTED_ZONE_ID}" \
    --change-batch "${CHANGE_BATCH}" \
    --query 'ChangeInfo.Id' --output text)
  aws route53 wait resource-record-sets-changed --id "${CHANGE_ID}"
  echo "[$(date -u +%FT%TZ)] status.paysecure.in INSYNC."
  exit 0
fi

if [[ "${TARGET_ARG}" == "ap-south-2" ]]; then
  ALB_ZONE="Z0172839485HYD"
  ALB_DNS="dualstack.paysecure-dr-alb-hyderabad-445566.ap-south-2.elb.amazonaws.com."
elif [[ "${TARGET_ARG}" == "ap-south-1" ]]; then
  ALB_ZONE="ZP97RAFLXTNZK"
  ALB_DNS="dualstack.paysecure-prod-alb-mumbai-112233.ap-south-1.elb.amazonaws.com."
else
  echo "ERROR: Invalid Indian region '${TARGET_ARG}'. RBI Data Localisation permits ap-south-1 or ap-south-2 only." >&2
  exit 1
fi

CHANGE_BATCH=$(cat <<EOF
{
  "Comment": "PaySecure DR emergency cutover to ${TARGET_ARG}",
  "Changes": [
    {
      "Action": "UPSERT",
      "ResourceRecordSet": {
        "Name": "api.paysecure.in.",
        "Type": "A",
        "AliasTarget": {
          "HostedZoneId": "${ALB_ZONE}",
          "DNSName": "${ALB_DNS}",
          "EvaluateTargetHealth": true
        }
      }
    }
  ]
}
EOF
)

echo "[$(date -u +%FT%TZ)] Updating Route 53 api.paysecure.in -> ${ALB_DNS}"
CHANGE_ID=$(aws route53 change-resource-record-sets \
  --hosted-zone-id "${HOSTED_ZONE_ID}" \
  --change-batch "${CHANGE_BATCH}" \
  --query 'ChangeInfo.Id' --output text)

aws route53 wait resource-record-sets-changed --id "${CHANGE_ID}"
echo "[$(date -u +%FT%TZ)] Route 53 change ${CHANGE_ID} INSYNC."
