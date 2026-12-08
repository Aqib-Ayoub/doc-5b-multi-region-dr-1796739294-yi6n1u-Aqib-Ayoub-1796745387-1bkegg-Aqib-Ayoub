output "aurora_global_cluster_id" {
  description = "Aurora PostgreSQL Global Cluster identifier"
  value       = module.database.global_cluster_id
}

output "aurora_primary_endpoint" {
  description = "Primary Aurora writer endpoint in ap-south-1"
  value       = module.database.primary_endpoint
}

output "aurora_dr_endpoint" {
  description = "Secondary Aurora endpoint in ap-south-2"
  value       = module.database.dr_endpoint
}

output "dynamodb_global_table_arn" {
  description = "DynamoDB Global Table ARN for idempotency and session locks"
  value       = module.dynamodb.table_arn
}

output "route53_composite_health_check_id" {
  description = "Route 53 calculated health check ID for Mumbai primary"
  value       = module.dns.composite_health_check_id
}

output "kms_multi_region_primary_arn" {
  description = "India-locked KMS Multi-Region CMK ARN"
  value       = module.security.primary_kms_key_arn
}
