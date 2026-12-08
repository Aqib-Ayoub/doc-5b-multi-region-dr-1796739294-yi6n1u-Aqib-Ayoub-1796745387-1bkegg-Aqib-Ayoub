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
variable "primary_kms_key_arn" { type = string }
variable "dr_kms_key_arn" { type = string }
variable "common_tags" { type = map(string) }

resource "aws_security_group" "msk_primary" {
  provider = aws.primary
  name     = "${var.project_name}-msk-primary-sg"
  vpc_id   = var.primary_vpc_id
  ingress {
    from_port   = 9094
    to_port     = 9094
    protocol    = "tcp"
    cidr_blocks = ["10.10.0.0/16", "10.20.0.0/16"]
  }
}

resource "aws_security_group" "msk_dr" {
  provider = aws.dr
  name     = "${var.project_name}-msk-dr-sg"
  vpc_id   = var.dr_vpc_id
  ingress {
    from_port   = 9094
    to_port     = 9094
    protocol    = "tcp"
    cidr_blocks = ["10.10.0.0/16", "10.20.0.0/16"]
  }
}

resource "aws_msk_cluster" "primary" {
  provider               = aws.primary
  cluster_name           = "${var.project_name}-msk-primary"
  kafka_version          = "3.5.1"
  number_of_broker_nodes = 6

  broker_node_group_info {
    instance_type   = "kafka.m5.xlarge"
    client_subnets  = var.primary_db_subnet_ids
    security_groups = [aws_security_group.msk_primary.id]
    storage_info {
      ebs_storage_info {
        volume_size = 1000
      }
    }
  }

  encryption_info {
    encryption_at_rest_kms_key_arn = var.primary_kms_key_arn
    encryption_in_transit {
      client_broker = "TLS"
      in_cluster    = true
    }
  }

  tags = merge(var.common_tags, { DR-Role = "primary" })
}

resource "aws_msk_cluster" "dr" {
  provider               = aws.dr
  cluster_name           = "${var.project_name}-msk-dr"
  kafka_version          = "3.5.1"
  number_of_broker_nodes = 3 # Cost-optimised 3-broker standby (scales to 6 on failover)

  broker_node_group_info {
    instance_type   = "kafka.m5.xlarge"
    client_subnets  = var.dr_db_subnet_ids
    security_groups = [aws_security_group.msk_dr.id]
    storage_info {
      ebs_storage_info {
        volume_size = 1000
      }
    }
  }

  encryption_info {
    encryption_at_rest_kms_key_arn = var.dr_kms_key_arn
    encryption_in_transit {
      client_broker = "TLS"
      in_cluster    = true
    }
  }

  tags = merge(var.common_tags, { DR-Role = "secondary" })
}

resource "aws_iam_role" "msk_replicator" {
  provider = aws.dr
  name     = "${var.project_name}-msk-replicator-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "kafka.amazonaws.com" }
    }]
  })
}

resource "aws_msk_replicator" "mumbai_to_hyderabad" {
  provider                   = aws.dr
  replicator_name            = "${var.project_name}-replicator"
  description                = "Continuous MSK topic and consumer offset replication (ap-south-1 -> ap-south-2)"
  service_execution_role_arn = aws_iam_role.msk_replicator.arn

  kafka_cluster {
    amazon_msk_cluster {
      msk_cluster_arn = aws_msk_cluster.primary.arn
    }
    vpc_config {
      subnet_ids         = var.primary_db_subnet_ids
      security_groups_ids = [aws_security_group.msk_primary.id]
    }
  }

  kafka_cluster {
    amazon_msk_cluster {
      msk_cluster_arn = aws_msk_cluster.dr.arn
    }
    vpc_config {
      subnet_ids         = var.dr_db_subnet_ids
      security_groups_ids = [aws_security_group.msk_dr.id]
    }
  }

  replication_info_list {
    source_kafka_cluster_arn = aws_msk_cluster.primary.arn
    target_kafka_cluster_arn = aws_msk_cluster.dr.arn
    target_compression_type  = "LZ4"

    topic_replication {
      topics_to_replicate           = ["tx-events", "settlement-triggers", "webhook-deliveries", "audit-logs"]
      copy_topic_configurations     = true
      copy_access_control_lists_for_topics = true
      detect_and_copy_new_topics    = true
    }

    consumer_group_replication {
      consumer_groups_to_replicate = [".*"]
      synchronise_consumer_group_offsets = true
    }
  }

  tags = var.common_tags
}
