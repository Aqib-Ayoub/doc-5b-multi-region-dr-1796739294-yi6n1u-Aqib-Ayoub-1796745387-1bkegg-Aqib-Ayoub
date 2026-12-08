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
variable "primary_db_subnet_ids" { type = list(string) }
variable "dr_db_subnet_ids" { type = list(string) }
variable "primary_vpc_id" { type = string }
variable "dr_vpc_id" { type = string }
variable "common_tags" { type = map(string) }

resource "aws_elasticache_subnet_group" "primary" {
  provider   = aws.primary
  name       = "${var.project_name}-redis-primary-subnets"
  subnet_ids = var.primary_db_subnet_ids
}

resource "aws_elasticache_subnet_group" "dr" {
  provider   = aws.dr
  name       = "${var.project_name}-redis-dr-subnets"
  subnet_ids = var.dr_db_subnet_ids
}

resource "aws_security_group" "redis_primary" {
  provider = aws.primary
  name     = "${var.project_name}-redis-primary-sg"
  vpc_id   = var.primary_vpc_id
  ingress {
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = ["10.10.0.0/16"]
  }
}

resource "aws_security_group" "redis_dr" {
  provider = aws.dr
  name     = "${var.project_name}-redis-dr-sg"
  vpc_id   = var.dr_vpc_id
  ingress {
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = ["10.20.0.0/16"]
  }
}

resource "aws_elasticache_global_replication_group" "global" {
  provider                            = aws.primary
  global_replication_group_id_suffix  = "${var.project_name}-global-redis"
  primary_replication_group_id        = aws_elasticache_replication_group.primary.id
  global_replication_group_description = "PaySecure Global Redis Datastore (ap-south-1 -> ap-south-2)"
}

resource "aws_elasticache_replication_group" "primary" {
  provider                   = aws.primary
  replication_group_id       = "${var.project_name}-redis-primary"
  description                = "PaySecure Redis Cluster Mode Primary"
  node_type                  = "cache.r6g.large"
  num_node_groups            = 3
  replicas_per_node_group    = 1
  engine                     = "redis"
  engine_version             = "7.0"
  parameter_group_name       = "default.redis7.cluster.on"
  subnet_group_name          = aws_elasticache_subnet_group.primary.name
  security_group_ids         = [aws_security_group.redis_primary.id]
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  tags                       = var.common_tags
}

resource "aws_elasticache_replication_group" "dr" {
  provider                    = aws.dr
  replication_group_id        = "${var.project_name}-redis-dr"
  description                 = "PaySecure Redis Global Datastore DR Secondary"
  global_replication_group_id = aws_elasticache_global_replication_group.global.global_replication_group_id
  node_type                   = "cache.r6g.large"
  subnet_group_name           = aws_elasticache_subnet_group.dr.name
  security_group_ids          = [aws_security_group.redis_dr.id]
  tags                        = var.common_tags
}
