provider "aws" {
  alias  = "primary"
  region = var.primary_region

  default_tags {
    tags = local.common_tags
  }
}

provider "aws" {
  alias  = "dr"
  region = var.dr_region

  default_tags {
    tags = merge(local.common_tags, {
      DR-Role = "secondary-hot-standby"
    })
  }
}

# Global provider for Route 53 & CloudWatch cross-region/CloudFront health metrics
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = local.common_tags
  }
}
