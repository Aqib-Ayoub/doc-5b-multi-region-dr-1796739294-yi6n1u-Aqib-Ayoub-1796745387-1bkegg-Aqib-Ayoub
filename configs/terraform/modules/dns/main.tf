terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      configuration_aliases = [aws.primary, aws.dr, aws.us_east_1]
    }
  }
}

variable "domain_name" { type = string }
variable "dr_tier" { type = string }
variable "primary_alb_dns" { type = string }
variable "primary_alb_zone_id" { type = string }
variable "dr_alb_dns" { type = string }
variable "dr_alb_zone_id" { type = string }
variable "slo_alarm_name" { type = string }
variable "common_tags" { type = map(string) }

resource "aws_route53_zone" "paysecure" {
  provider = aws.us_east_1
  name     = var.domain_name
  tags     = var.common_tags
}

# DNSSEC Protection (Mitigates RB-03 DNS Poisoning)
resource "aws_kms_key" "dnssec" {
  provider                 = aws.us_east_1
  customer_master_key_spec = "ECC_NIST_P256"
  key_usage                = "SIGN_VERIFY"
  description              = "DNSSEC Key Signing Key for paysecure.in"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowRoute53DNSSEC"
        Effect    = "Allow"
        Principal = { Service = "dnssec-route53.amazonaws.com" }
        Action    = ["kms:DescribeKey", "kms:GetPublicKey", "kms:Sign"]
        Resource  = "*"
      }
    ]
  })
}

resource "aws_route53_key_signing_key" "paysecure" {
  provider                   = aws.us_east_1
  hosted_zone_id             = aws_route53_zone.paysecure.id
  key_management_service_arn = aws_kms_key.dnssec.arn
  name                       = "paysecure-ksk"
}

resource "aws_route53_hosted_zone_dnssec" "paysecure" {
  provider       = aws.us_east_1
  hosted_zone_id = aws_route53_key_signing_key.paysecure.hosted_zone_id
}

# Child Health Check 1: Deep HTTPS API Check (ap-south-1)
resource "aws_route53_health_check" "payment_api_primary" {
  provider          = aws.us_east_1
  fqdn              = "alb-mumbai.${var.domain_name}"
  port              = 443
  type              = "HTTPS_STR_MATCH"
  resource_path     = "/health/deep"
  search_string     = "\"status\":\"UP\""
  failure_threshold = 3
  request_interval  = 10
  enable_sni        = true
  measure_latency   = true
  tags              = merge(var.common_tags, { Name = "hc-mumbai-deep-api" })
}

# Child Health Check 2: CloudWatch Application SLO Alarm Health Check
resource "aws_route53_health_check" "payment_api_slo_alarm" {
  provider                       = aws.us_east_1
  type                           = "CLOUDWATCH_METRIC"
  cloudwatch_alarm_name          = var.slo_alarm_name
  cloudwatch_alarm_region        = "ap-south-2"
  insufficient_data_health_status = "Healthy"
  tags                           = merge(var.common_tags, { Name = "hc-mumbai-api-slo" })
}

# Calculated Composite Health Check (Requires both/threshold healthy)
resource "aws_route53_health_check" "primary_composite" {
  provider          = aws.us_east_1
  type              = "CALCULATED"
  health_threshold  = 2
  inverted          = false
  child_healthchecks = [
    aws_route53_health_check.payment_api_primary.id,
    aws_route53_health_check.payment_api_slo_alarm.id,
  ]
  tags = merge(var.common_tags, { Name = "hc-paysecure-mumbai-composite" })
}

# Secondary Region Health Check (ap-south-2)
resource "aws_route53_health_check" "payment_api_dr" {
  provider          = aws.us_east_1
  fqdn              = "alb-hyderabad.${var.domain_name}"
  port              = 443
  type              = "HTTPS_STR_MATCH"
  resource_path     = "/health/deep"
  search_string     = "\"status\":\"UP\""
  failure_threshold = 3
  request_interval  = 10
  enable_sni        = true
  tags              = merge(var.common_tags, { Name = "hc-hyderabad-deep-api" })
}

# Primary Failover Record (ap-south-1)
resource "aws_route53_record" "api_primary" {
  provider        = aws.us_east_1
  zone_id         = aws_route53_zone.paysecure.id
  name            = "api.${var.domain_name}"
  type            = "A"
  set_identifier  = "paysecure-api-primary-mumbai"
  health_check_id = aws_route53_health_check.primary_composite.id

  failover_routing_policy {
    type = "PRIMARY"
  }

  alias {
    name                   = var.primary_alb_dns
    zone_id                = var.primary_alb_zone_id
    evaluate_target_health = true
  }
}

# Secondary Failover Record (ap-south-2)
resource "aws_route53_record" "api_secondary" {
  provider        = aws.us_east_1
  zone_id         = aws_route53_zone.paysecure.id
  name            = "api.${var.domain_name}"
  type            = "A"
  set_identifier  = "paysecure-api-secondary-hyderabad"
  health_check_id = aws_route53_health_check.payment_api_dr.id

  failover_routing_policy {
    type = "SECONDARY"
  }

  alias {
    name                   = var.dr_alb_dns
    zone_id                = var.dr_alb_zone_id
    evaluate_target_health = true
  }
}

output "composite_health_check_id" { value = aws_route53_health_check.primary_composite.id }
