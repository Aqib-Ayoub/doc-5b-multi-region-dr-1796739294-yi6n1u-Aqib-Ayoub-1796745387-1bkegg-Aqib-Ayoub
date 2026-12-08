terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.40"
    }
  }

  backend "s3" {
    bucket         = "paysecure-tfstate-ap-south-1"
    key            = "multi-region-dr/terraform.tfstate"
    region         = "ap-south-1"
    encrypt        = true
    kms_key_id     = "alias/paysecure-tfstate-cmk"
    dynamodb_table = "paysecure-terraform-state-lock"
  }
}
