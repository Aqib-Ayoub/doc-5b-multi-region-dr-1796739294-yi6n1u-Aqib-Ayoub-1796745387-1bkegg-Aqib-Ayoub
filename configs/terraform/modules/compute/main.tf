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
variable "eks_version" { type = string }
variable "primary_subnet_ids" { type = list(string) }
variable "dr_subnet_ids" { type = list(string) }
variable "primary_kms_key_arn" { type = string }
variable "dr_kms_key_arn" { type = string }
variable "primary_desired_nodes" { type = number }
variable "dr_desired_nodes" { type = number }
variable "common_tags" { type = map(string) }

data "aws_iam_policy_document" "eks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "eks_cluster" {
  provider           = aws.primary
  name               = "${var.project_name}-eks-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.eks_assume.json
}

resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  provider   = aws.primary
  role       = aws_iam_role.eks_cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

data "aws_iam_policy_document" "node_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "eks_node" {
  provider           = aws.primary
  name               = "${var.project_name}-eks-node-role"
  assume_role_policy = data.aws_iam_policy_document.node_assume.json
}

resource "aws_iam_role_policy_attachment" "node_policies" {
  provider = aws.primary
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  ])
  role       = aws_iam_role.eks_node.name
  policy_arn = each.value
}

# Primary EKS Cluster (ap-south-1) — Supported version 1.31 (fixes EOL 1.28 from ERR-05)
resource "aws_eks_cluster" "primary" {
  provider = aws.primary
  name     = "${var.project_name}-primary"
  role_arn = aws_iam_role.eks_cluster.arn
  version  = var.eks_version

  vpc_config {
    subnet_ids              = var.primary_subnet_ids
    endpoint_private_access = true
    endpoint_public_access  = false
  }

  encryption_config {
    provider {
      key_arn = var.primary_kms_key_arn
    }
    resources = ["secrets"]
  }

  tags = merge(var.common_tags, { DR-Role = "primary" })
}

resource "aws_eks_node_group" "primary_core" {
  provider        = aws.primary
  cluster_name    = aws_eks_cluster.primary.name
  node_group_name = "core-workers"
  node_role_arn   = aws_iam_role.eks_node.arn
  subnet_ids      = var.primary_subnet_ids
  instance_types  = ["m6i.xlarge"]
  ami_type        = "BOTTLEROCKET_x86_64"

  scaling_config {
    desired_size = var.primary_desired_nodes
    min_size     = 12
    max_size     = 48
  }
}

resource "aws_iam_openid_connect_provider" "primary" {
  provider        = aws.primary
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["9e99a48a9960b14926bb7f3b02e22da2b0ab7280"]
  url             = aws_eks_cluster.primary.identity[0].oidc[0].issuer
}

resource "aws_eks_addon" "primary_addons" {
  provider     = aws.primary
  for_each     = toset(["vpc-cni", "coredns", "kube-proxy"])
  cluster_name = aws_eks_cluster.primary.name
  addon_name   = each.value
}

# Secondary DR EKS Cluster (ap-south-2) — Warm Pool (6 nodes) with Karpenter burst to 48
resource "aws_eks_cluster" "dr" {
  provider = aws.dr
  name     = "${var.project_name}-dr"
  role_arn = aws_iam_role.eks_cluster.arn
  version  = var.eks_version

  vpc_config {
    subnet_ids              = var.dr_subnet_ids
    endpoint_private_access = true
    endpoint_public_access  = false
  }

  encryption_config {
    provider {
      key_arn = var.dr_kms_key_arn
    }
    resources = ["secrets"]
  }

  tags = merge(var.common_tags, { DR-Role = "secondary" })
}

resource "aws_eks_node_group" "dr_warm" {
  provider        = aws.dr
  cluster_name    = aws_eks_cluster.dr.name
  node_group_name = "dr-warm-workers"
  node_role_arn   = aws_iam_role.eks_node.arn
  subnet_ids      = var.dr_subnet_ids
  instance_types  = ["m6i.xlarge"]
  ami_type        = "BOTTLEROCKET_x86_64"

  scaling_config {
    desired_size = var.dr_desired_nodes
    min_size     = 6
    max_size     = 48
  }
}

resource "aws_iam_openid_connect_provider" "dr" {
  provider        = aws.dr
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["9e99a48a9960b14926bb7f3b02e22da2b0ab7280"]
  url             = aws_eks_cluster.dr.identity[0].oidc[0].issuer
}

resource "aws_eks_addon" "dr_addons" {
  provider     = aws.dr
  for_each     = toset(["vpc-cni", "coredns", "kube-proxy"])
  cluster_name = aws_eks_cluster.dr.name
  addon_name   = each.value
}

output "primary_cluster_name" { value = aws_eks_cluster.primary.name }
output "dr_cluster_name" { value = aws_eks_cluster.dr.name }
