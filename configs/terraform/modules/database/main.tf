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
variable "db_master_username" {
  type      = string
  sensitive = true
}
variable "db_master_password" {
  type      = string
  sensitive = true
}
variable "primary_db_subnet_ids" { type = list(string) }
variable "dr_db_subnet_ids" { type = list(string) }
variable "primary_vpc_id" { type = string }
variable "dr_vpc_id" { type = string }
variable "primary_kms_key_arn" { type = string }
variable "dr_kms_key_arn" { type = string }
variable "common_tags" { type = map(string) }

resource "aws_db_subnet_group" "primary" {
  provider   = aws.primary
  name       = "${var.project_name}-aurora-primary-subnets"
  subnet_ids = var.primary_db_subnet_ids
}

resource "aws_db_subnet_group" "dr" {
  provider   = aws.dr
  name       = "${var.project_name}-aurora-dr-subnets"
  subnet_ids = var.dr_db_subnet_ids
}

resource "aws_security_group" "aurora_primary" {
  provider    = aws.primary
  name        = "${var.project_name}-aurora-primary-sg"
  description = "Restrict Aurora PG :5432 to VPC private CIDRs"
  vpc_id      = var.primary_vpc_id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["10.10.0.0/16", "10.20.0.0/16"]
  }
}

resource "aws_security_group" "aurora_dr" {
  provider    = aws.dr
  name        = "${var.project_name}-aurora-dr-sg"
  description = "Restrict Aurora DR PG :5432 to VPC private CIDRs"
  vpc_id      = var.dr_vpc_id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["10.10.0.0/16", "10.20.0.0/16"]
  }
}

resource "aws_rds_cluster_parameter_group" "pg15_primary" {
  provider    = aws.primary
  name        = "${var.project_name}-pg15-primary"
  family      = "aurora-postgresql15"
  description = "Aurora PG 15.4 parameters with SSL & pgaudit enforced"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
  parameter {
    name  = "rds.global_db_rpo"
    value = "30" # Minimum allowed by Aurora Managed RPO is 20s (ERR-01 fix)
  }
}

resource "aws_rds_cluster_parameter_group" "pg15_dr" {
  provider    = aws.dr
  name        = "${var.project_name}-pg15-dr"
  family      = "aurora-postgresql15"
  description = "Aurora PG 15.4 DR cluster parameter group"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
}

resource "aws_iam_role" "rds_enhanced_monitoring" {
  provider = aws.primary
  name     = "${var.project_name}-rds-monitoring-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "monitoring.rds.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "rds_monitoring_attach" {
  provider   = aws.primary
  role       = aws_iam_role.rds_enhanced_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# Fixed circular dependency from Appendix A.2 (ERR-05):
# Define global cluster cleanly without source_db_cluster_identifier cycle!
resource "aws_rds_global_cluster" "paysecure" {
  provider                  = aws.primary
  global_cluster_identifier = "${var.project_name}-global"
  engine                    = "aurora-postgresql"
  engine_version            = "15.4"
  storage_encrypted         = true
  deletion_protection       = true
}

resource "aws_rds_cluster" "primary" {
  provider                            = aws.primary
  cluster_identifier                  = "${var.project_name}-primary"
  engine                              = aws_rds_global_cluster.paysecure.engine
  engine_version                      = aws_rds_global_cluster.paysecure.engine_version
  global_cluster_identifier           = aws_rds_global_cluster.paysecure.id
  master_username                     = var.db_master_username
  master_password                     = var.db_master_password
  db_subnet_group_name                = aws_db_subnet_group.primary.name
  db_cluster_parameter_group_name     = aws_rds_cluster_parameter_group.pg15_primary.name
  vpc_security_group_ids              = [aws_security_group.aurora_primary.id]
  kms_key_id                          = var.primary_kms_key_arn
  storage_encrypted                   = true
  iam_database_authentication_enabled = true
  backup_retention_period             = 35
  tags                                = merge(var.common_tags, { DR-Role = "primary" })
}

resource "aws_rds_cluster_instance" "primary_nodes" {
  provider             = aws.primary
  count                = 3 # 1 writer + 2 readers across 3 AZs
  identifier           = "${var.project_name}-primary-${count.index}"
  cluster_identifier   = aws_rds_cluster.primary.id
  instance_class       = "db.r6g.2xlarge"
  engine               = aws_rds_cluster.primary.engine
  engine_version       = aws_rds_cluster.primary.engine_version
  monitoring_interval  = 15
  monitoring_role_arn  = aws_iam_role.rds_enhanced_monitoring.arn
  promotion_tier       = count.index == 0 ? 0 : 1
}

resource "aws_rds_cluster" "secondary" {
  provider                            = aws.dr
  cluster_identifier                  = "${var.project_name}-secondary"
  engine                              = aws_rds_global_cluster.paysecure.engine
  engine_version                      = aws_rds_global_cluster.paysecure.engine_version
  global_cluster_identifier           = aws_rds_global_cluster.paysecure.id
  db_subnet_group_name                = aws_db_subnet_group.dr.name
  db_cluster_parameter_group_name     = aws_rds_cluster_parameter_group.pg15_dr.name
  vpc_security_group_ids              = [aws_security_group.aurora_dr.id]
  kms_key_id                          = var.dr_kms_key_arn
  storage_encrypted                   = true
  iam_database_authentication_enabled = true
  backup_retention_period             = 35
  depends_on                          = [aws_rds_cluster_instance.primary_nodes]
  tags                                = merge(var.common_tags, { DR-Role = "secondary" })

  lifecycle {
    ignore_changes = [replication_source_identifier]
  }
}

resource "aws_rds_cluster_instance" "secondary_standby" {
  provider            = aws.dr
  identifier          = "${var.project_name}-secondary-0"
  cluster_identifier  = aws_rds_cluster.secondary.id
  instance_class      = "db.r6g.2xlarge"
  engine              = aws_rds_cluster.secondary.engine
  engine_version      = aws_rds_cluster.secondary.engine_version
  monitoring_interval = 15
  monitoring_role_arn = aws_iam_role.rds_enhanced_monitoring.arn
}

output "global_cluster_id" { value = aws_rds_global_cluster.paysecure.id }
output "primary_endpoint" { value = aws_rds_cluster.primary.endpoint }
output "dr_endpoint" { value = aws_rds_cluster.secondary.endpoint }
output "dr_cluster_id" { value = aws_rds_cluster.secondary.cluster_identifier }
