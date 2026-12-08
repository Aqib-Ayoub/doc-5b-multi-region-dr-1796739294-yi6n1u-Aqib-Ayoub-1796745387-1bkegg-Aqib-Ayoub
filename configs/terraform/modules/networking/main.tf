terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      configuration_aliases = [aws.primary, aws.dr]
    }
  }
}

variable "project_name" {
  description = "Project prefix"
  type        = string
}

variable "primary_region" {
  description = "Primary AWS region"
  type        = string
}

variable "dr_region" {
  description = "DR AWS region"
  type        = string
}

variable "primary_vpc_cidr" {
  description = "CIDR block for ap-south-1 VPC"
  type        = string
}

variable "dr_vpc_cidr" {
  description = "CIDR block for ap-south-2 VPC"
  type        = string
}

variable "common_tags" {
  description = "Standard resource tags"
  type        = map(string)
}

locals {
  az_offsets = [0, 1, 2]
}

resource "aws_vpc" "primary" {
  provider             = aws.primary
  cidr_block           = var.primary_vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = merge(var.common_tags, { Name = "${var.project_name}-vpc-ap-south-1" })
}

resource "aws_vpc" "dr" {
  provider             = aws.dr
  cidr_block           = var.dr_vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = merge(var.common_tags, { Name = "${var.project_name}-vpc-ap-south-2" })
}

resource "aws_subnet" "primary_public" {
  provider                = aws.primary
  count                   = 3
  vpc_id                  = aws_vpc.primary.id
  cidr_block              = cidrsubnet(var.primary_vpc_cidr, 8, count.index + 1)
  availability_zone       = "${var.primary_region}${["a", "b", "c"][count.index]}"
  map_public_ip_on_launch = false
  tags                    = merge(var.common_tags, { Name = "${var.project_name}-pub-1${["a", "b", "c"][count.index]}" })
}

resource "aws_subnet" "primary_app" {
  provider          = aws.primary
  count             = 3
  vpc_id            = aws_vpc.primary.id
  cidr_block        = cidrsubnet(var.primary_vpc_cidr, 8, count.index + 11)
  availability_zone = "${var.primary_region}${["a", "b", "c"][count.index]}"
  tags              = merge(var.common_tags, { Name = "${var.project_name}-app-1${["a", "b", "c"][count.index]}" })
}

resource "aws_subnet" "primary_db" {
  provider          = aws.primary
  count             = 3
  vpc_id            = aws_vpc.primary.id
  cidr_block        = cidrsubnet(var.primary_vpc_cidr, 8, count.index + 21)
  availability_zone = "${var.primary_region}${["a", "b", "c"][count.index]}"
  tags              = merge(var.common_tags, { Name = "${var.project_name}-db-1${["a", "b", "c"][count.index]}" })
}

resource "aws_subnet" "dr_public" {
  provider                = aws.dr
  count                   = 3
  vpc_id                  = aws_vpc.dr.id
  cidr_block              = cidrsubnet(var.dr_vpc_cidr, 8, count.index + 1)
  availability_zone       = "${var.dr_region}${["a", "b", "c"][count.index]}"
  map_public_ip_on_launch = false
  tags                    = merge(var.common_tags, { Name = "${var.project_name}-dr-pub-2${["a", "b", "c"][count.index]}" })
}

resource "aws_subnet" "dr_app" {
  provider          = aws.dr
  count             = 3
  vpc_id            = aws_vpc.dr.id
  cidr_block        = cidrsubnet(var.dr_vpc_cidr, 8, count.index + 11)
  availability_zone = "${var.dr_region}${["a", "b", "c"][count.index]}"
  tags              = merge(var.common_tags, { Name = "${var.project_name}-dr-app-2${["a", "b", "c"][count.index]}" })
}

resource "aws_subnet" "dr_db" {
  provider          = aws.dr
  count             = 3
  vpc_id            = aws_vpc.dr.id
  cidr_block        = cidrsubnet(var.dr_vpc_cidr, 8, count.index + 21)
  availability_zone = "${var.dr_region}${["a", "b", "c"][count.index]}"
  tags              = merge(var.common_tags, { Name = "${var.project_name}-dr-db-2${["a", "b", "c"][count.index]}" })
}

# Transit Gateways & Cross-Region Peering (India-Only Backbone)
resource "aws_ec2_transit_gateway" "primary" {
  provider    = aws.primary
  description = "PaySecure Primary Transit Gateway (ap-south-1)"
  tags        = merge(var.common_tags, { Name = "${var.project_name}-tgw-primary" })
}

resource "aws_ec2_transit_gateway" "dr" {
  provider    = aws.dr
  description = "PaySecure DR Transit Gateway (ap-south-2)"
  tags        = merge(var.common_tags, { Name = "${var.project_name}-tgw-dr" })
}

resource "aws_ec2_transit_gateway_peering_attachment" "india_cross_region" {
  provider                = aws.primary
  peer_region             = var.dr_region
  peer_transit_gateway_id = aws_ec2_transit_gateway.dr.id
  transit_gateway_id      = aws_ec2_transit_gateway.primary.id
  tags                    = merge(var.common_tags, { Name = "${var.project_name}-tgw-mum-hyd-peering" })
}

# ALBs in Both Regions
resource "aws_security_group" "primary_alb" {
  provider    = aws.primary
  name        = "${var.project_name}-alb-primary-sg"
  description = "Allow TLS 1.3 ingress to Primary ALB"
  vpc_id      = aws_vpc.primary.id

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.primary_vpc_cidr]
  }
}

resource "aws_security_group" "dr_alb" {
  provider    = aws.dr
  name        = "${var.project_name}-alb-dr-sg"
  description = "Allow TLS 1.3 ingress to DR ALB"
  vpc_id      = aws_vpc.dr.id

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.dr_vpc_cidr]
  }
}

resource "aws_lb" "primary" {
  provider           = aws.primary
  name               = "${var.project_name}-prod-alb-mumbai"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.primary_alb.id]
  subnets            = aws_subnet.primary_public[*].id
  drop_invalid_header_fields = true
  tags               = merge(var.common_tags, { Name = "${var.project_name}-alb-mumbai" })
}

resource "aws_lb" "dr" {
  provider           = aws.dr
  name               = "${var.project_name}-dr-alb-hyderabad"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.dr_alb.id]
  subnets            = aws_subnet.dr_public[*].id
  drop_invalid_header_fields = true
  tags               = merge(var.common_tags, { Name = "${var.project_name}-alb-hyderabad" })
}

output "primary_vpc_id" { value = aws_vpc.primary.id }
output "dr_vpc_id" { value = aws_vpc.dr.id }
output "primary_private_app_subnet_ids" { value = aws_subnet.primary_app[*].id }
output "dr_private_app_subnet_ids" { value = aws_subnet.dr_app[*].id }
output "primary_private_db_subnet_ids" { value = aws_subnet.primary_db[*].id }
output "dr_private_db_subnet_ids" { value = aws_subnet.dr_db[*].id }
output "primary_alb_dns_name" { value = aws_lb.primary.dns_name }
output "primary_alb_zone_id" { value = aws_lb.primary.zone_id }
output "dr_alb_dns_name" { value = aws_lb.dr.dns_name }
output "dr_alb_zone_id" { value = aws_lb.dr.zone_id }
