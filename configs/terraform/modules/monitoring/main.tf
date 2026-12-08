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
variable "aurora_dr_cluster_id" { type = string }
variable "dynamodb_table_name" { type = string }
variable "common_tags" { type = map(string) }

resource "aws_sns_topic" "dr_p1_alerts" {
  provider = aws.dr
  name     = "${var.project_name}-dr-p1-pagerduty"
  tags     = var.common_tags
}

# Independent Monitoring Hosted in ap-south-2 (Survives ap-south-1 Total Failure)
resource "aws_cloudwatch_metric_alarm" "aurora_repl_lag" {
  provider            = aws.dr
  alarm_name          = "${var.project_name}-aurora-repl-lag-p1"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "AuroraGlobalDBReplicationLag"
  namespace           = "AWS/RDS"
  period              = 60
  statistic           = "Maximum"
  threshold           = 500
  alarm_description   = "P1: Aurora Global DB lag exceeded 500ms for 2 consecutive checks"
  alarm_actions       = [aws_sns_topic.dr_p1_alerts.arn]
  dimensions = {
    DBClusterIdentifier = var.aurora_dr_cluster_id
  }
}

resource "aws_cloudwatch_metric_alarm" "dynamodb_repl_lag" {
  provider            = aws.dr
  alarm_name          = "${var.project_name}-dynamodb-repl-lag-p1"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "ReplicationLatency"
  namespace           = "AWS/DynamoDB"
  period              = 60
  statistic           = "Maximum"
  threshold           = 1000
  alarm_description   = "P1: DynamoDB Global Table replication lag > 1000ms for 3 checks"
  alarm_actions       = [aws_sns_topic.dr_p1_alerts.arn]
  dimensions = {
    TableName       = var.dynamodb_table_name
    ReceivingRegion = "ap-south-2"
  }
}

resource "aws_cloudwatch_metric_alarm" "api_slo_breach" {
  provider            = aws.dr
  alarm_name          = "${var.project_name}-mumbai-api-slo-breach"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 2
  metric_name         = "SuccessRate2xxPercent"
  namespace           = "PaySecure/PaymentAPI"
  period              = 60
  statistic           = "Average"
  threshold           = 99.5
  alarm_description   = "P1: Payment API 2xx success rate dropped below 99.5% for 2 minutes"
  alarm_actions       = [aws_sns_topic.dr_p1_alerts.arn]
}

output "api_slo_alarm_name" { value = aws_cloudwatch_metric_alarm.api_slo_breach.alarm_name }
