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
variable "dr_region" { type = string }
variable "primary_kms_key_arn" { type = string }
variable "dr_kms_key_arn" { type = string }
variable "common_tags" { type = map(string) }

resource "aws_dynamodb_table" "idempotency_sessions" {
  provider         = aws.primary
  name             = "${var.project_name}-idempotency-sessions"
  billing_mode     = "PROVISIONED"
  read_capacity    = 10000
  write_capacity   = 5000
  hash_key         = "pk"
  range_key        = "sk"
  stream_enabled   = true
  stream_view_type = "NEW_AND_OLD_IMAGES"

  attribute {
    name = "pk"
    type = "S"
  }

  attribute {
    name = "sk"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = var.primary_kms_key_arn
  }

  point_in_time_recovery {
    enabled = true
  }

  # Global Table v2019.11.21 replica strictly within India (ap-south-2)
  replica {
    region_name            = var.dr_region
    kms_key_arn            = var.dr_kms_key_arn
    point_in_time_recovery = true
  }

  tags = merge(var.common_tags, { Name = "${var.project_name}-idempotency-global" })
}

output "table_name" { value = aws_dynamodb_table.idempotency_sessions.name }
output "table_arn" { value = aws_dynamodb_table.idempotency_sessions.arn }
