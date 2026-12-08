locals {
  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    CostCenter  = "CC-PAY-INFRA-01"
    DR-Tier     = var.dr_tier
    Compliance  = "RBI-PCI-DSS-INDIA-ONLY"
    ManagedBy   = "Terraform"
  }
}

module "security" {
  source = "./modules/security"
  providers = {
    aws.primary = aws.primary
    aws.dr      = aws.dr
  }
  project_name = var.project_name
  environment  = var.environment
  dr_tier      = var.dr_tier
  common_tags  = local.common_tags
}

module "networking" {
  source = "./modules/networking"
  providers = {
    aws.primary = aws.primary
    aws.dr      = aws.dr
  }
  project_name     = var.project_name
  primary_region   = var.primary_region
  dr_region        = var.dr_region
  primary_vpc_cidr = "10.10.0.0/16"
  dr_vpc_cidr      = "10.20.0.0/16"
  common_tags      = local.common_tags
}

module "compute" {
  source = "./modules/compute"
  providers = {
    aws.primary = aws.primary
    aws.dr      = aws.dr
  }
  project_name          = var.project_name
  eks_version           = var.eks_version
  primary_subnet_ids    = module.networking.primary_private_app_subnet_ids
  dr_subnet_ids         = module.networking.dr_private_app_subnet_ids
  primary_kms_key_arn   = module.security.primary_kms_key_arn
  dr_kms_key_arn        = module.security.dr_kms_replica_arn
  primary_desired_nodes = 24
  dr_desired_nodes      = 6 # Cost-optimised warm pool (bursts to 24 via Karpenter)
  common_tags           = local.common_tags
}

module "database" {
  source = "./modules/database"
  providers = {
    aws.primary = aws.primary
    aws.dr      = aws.dr
  }
  project_name            = var.project_name
  db_master_username      = var.db_master_username
  db_master_password      = var.db_master_password
  primary_db_subnet_ids   = module.networking.primary_private_db_subnet_ids
  dr_db_subnet_ids        = module.networking.dr_private_db_subnet_ids
  primary_vpc_id          = module.networking.primary_vpc_id
  dr_vpc_id               = module.networking.dr_vpc_id
  primary_kms_key_arn     = module.security.primary_kms_key_arn
  dr_kms_key_arn          = module.security.dr_kms_replica_arn
  common_tags             = local.common_tags
}

module "dynamodb" {
  source = "./modules/dynamodb"
  providers = {
    aws.primary = aws.primary
    aws.dr      = aws.dr
  }
  project_name        = var.project_name
  dr_region           = var.dr_region
  primary_kms_key_arn = module.security.primary_kms_key_arn
  dr_kms_key_arn      = module.security.dr_kms_replica_arn
  common_tags         = local.common_tags
}

module "cache" {
  source = "./modules/cache"
  providers = {
    aws.primary = aws.primary
    aws.dr      = aws.dr
  }
  project_name          = var.project_name
  primary_db_subnet_ids = module.networking.primary_private_db_subnet_ids
  dr_db_subnet_ids      = module.networking.dr_private_db_subnet_ids
  primary_vpc_id        = module.networking.primary_vpc_id
  dr_vpc_id             = module.networking.dr_vpc_id
  common_tags           = local.common_tags
}

module "messaging" {
  source = "./modules/messaging"
  providers = {
    aws.primary = aws.primary
    aws.dr      = aws.dr
  }
  project_name          = var.project_name
  primary_db_subnet_ids = module.networking.primary_private_db_subnet_ids
  dr_db_subnet_ids      = module.networking.dr_private_db_subnet_ids
  primary_vpc_id        = module.networking.primary_vpc_id
  dr_vpc_id             = module.networking.dr_vpc_id
  primary_kms_key_arn   = module.security.primary_kms_key_arn
  dr_kms_key_arn        = module.security.dr_kms_replica_arn
  common_tags           = local.common_tags
}

module "monitoring" {
  source = "./modules/monitoring"
  providers = {
    aws.primary = aws.primary
    aws.dr      = aws.dr
  }
  project_name          = var.project_name
  aurora_dr_cluster_id  = module.database.dr_cluster_id
  dynamodb_table_name   = module.dynamodb.table_name
  common_tags           = local.common_tags
}

module "dns" {
  source = "./modules/dns"
  providers = {
    aws.primary   = aws.primary
    aws.dr        = aws.dr
    aws.us_east_1 = aws.us_east_1
  }
  domain_name         = var.domain_name
  dr_tier             = var.dr_tier
  primary_alb_dns     = module.networking.primary_alb_dns_name
  primary_alb_zone_id = module.networking.primary_alb_zone_id
  dr_alb_dns          = module.networking.dr_alb_dns_name
  dr_alb_zone_id      = module.networking.dr_alb_zone_id
  slo_alarm_name      = module.monitoring.api_slo_alarm_name
  common_tags         = local.common_tags
}
