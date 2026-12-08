terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      configuration_aliases = [aws.primary, aws.dr]
    }
  }
}

variable "project_name" { type = string }
variable "environment" { type = string }
variable "dr_tier" { type = string }
variable "common_tags" { type = map(string) }

# India-Locked Multi-Region KMS Key (ap-south-1 Primary + ap-south-2 Replica)
resource "aws_kms_key" "primary_mrk" {
  provider                = aws.primary
  description             = "PaySecure CDE & Payment Data Multi-Region Key (India-Only)"
  multi_region            = true
  enable_key_rotation     = true
  deletion_window_in_days = 30
  tags                    = merge(var.common_tags, { Name = "${var.project_name}-cde-mrk" })
}

resource "aws_kms_alias" "primary_mrk" {
  provider      = aws.primary
  name          = "alias/${var.project_name}-cde-cmk"
  target_key_id = aws_kms_key.primary_mrk.key_id
}

resource "aws_kms_replica_key" "dr_mrk" {
  provider                = aws.dr
  description             = "PaySecure CDE Multi-Region Replica Key (ap-south-2)"
  primary_key_arn         = aws_kms_key.primary_mrk.arn
  deletion_window_in_days = 30
  tags                    = merge(var.common_tags, { Name = "${var.project_name}-cde-mrk-dr" })
}

resource "aws_kms_alias" "dr_mrk" {
  provider      = aws.dr
  name          = "alias/${var.project_name}-cde-cmk"
  target_key_id = aws_kms_replica_key.dr_mrk.key_id
}

# Cross-Region Secrets Manager Replication (90-Day Auto Rotation Ready)
resource "aws_secretsmanager_secret" "aurora_creds" {
  provider   = aws.primary
  name       = "${var.project_name}/${var.environment}/aurora-creds"
  kms_key_id = aws_kms_key.primary_mrk.arn

  replica {
    region     = "ap-south-2"
    kms_key_id = aws_kms_replica_key.dr_mrk.arn
  }

  tags = var.common_tags
}

# Identical WAFv2 WebACLs Deployed to Both Regions (Zero Drift)
resource "aws_wafv2_web_acl" "primary" {
  provider    = aws.primary
  name        = "${var.project_name}-waf-primary"
  scope       = "REGIONAL"
  description = "PaySecure WAF protecting Mumbai ALB"

  default_action {
    allow {}
  }

  rule {
    name     = "EdgeRateLimit2000"
    priority = 1
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = 2000
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "PaySecureEdgeRateLimitPrimary"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "PaySecureWAFPrimary"
    sampled_requests_enabled   = true
  }
}

resource "aws_wafv2_web_acl" "dr" {
  provider    = aws.dr
  name        = "${var.project_name}-waf-dr"
  scope       = "REGIONAL"
  description = "PaySecure WAF protecting Hyderabad ALB (Parity Enforced)"

  default_action {
    allow {}
  }

  rule {
    name     = "EdgeRateLimit2000"
    priority = 1
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = 2000
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "PaySecureEdgeRateLimitDR"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "PaySecureWAFDR"
    sampled_requests_enabled   = true
  }
}

output "primary_kms_key_arn" { value = aws_kms_key.primary_mrk.arn }
output "dr_kms_replica_arn" { value = aws_kms_replica_key.dr_mrk.arn }
