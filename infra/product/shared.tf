# Shared infrastructure the product layer runs on.
#
# These belong to the Infrastructure and data role (docs/architecture.md, Ownership).
# Each one is only created here when its variable is null, so the product layer can be
# deployed before the shared stack exists. Pass the shared stack's IDs to stop creating them.
#
# Networking follows the architecture's current proposal: public subnets with public IPs,
# no NAT gateway (a fixed hourly cost against the Learner Lab budget), inbound traffic
# restricted by security groups.

data "aws_caller_identity" "current" {}

data "aws_iam_role" "lab" {
  name = var.lab_role_name
}

data "aws_vpc" "default" {
  count   = var.vpc_id == null ? 1 : 0
  default = true
}

data "aws_subnets" "default" {
  count = var.public_subnet_ids == null ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [local.vpc_id]
  }

  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

# CloudFront's origin-facing IP ranges, so the ALB can refuse traffic that skips CloudFront.
data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

locals {
  vpc_id     = var.vpc_id != null ? var.vpc_id : data.aws_vpc.default[0].id
  subnet_ids = var.public_subnet_ids != null ? var.public_subnet_ids : data.aws_subnets.default[0].ids

  alb_sg_id = var.alb_security_group_id != null ? var.alb_security_group_id : aws_security_group.alb[0].id
  api_sg_id = var.api_security_group_id != null ? var.api_security_group_id : aws_security_group.api[0].id

  cluster_name  = var.ecs_cluster_name != null ? var.ecs_cluster_name : aws_ecs_cluster.interim[0].name
  log_group     = var.api_log_group_name != null ? var.api_log_group_name : aws_cloudwatch_log_group.api[0].name
  web_bucket    = var.web_bucket_name != null ? var.web_bucket_name : "badger-web-${data.aws_caller_identity.current.account_id}"
  lab_role_arn  = data.aws_iam_role.lab.arn
}

# ---------- Interim security groups ----------

resource "aws_security_group" "alb" {
  count       = var.alb_security_group_id == null ? 1 : 0
  name        = "badger-product-alb"
  description = "Badger ALB: HTTP in (from CloudFront by default)"
  vpc_id      = local.vpc_id

  ingress {
    description     = "HTTP from CloudFront"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    prefix_list_ids = var.alb_cloudfront_only ? [data.aws_ec2_managed_prefix_list.cloudfront.id] : []
    cidr_blocks     = var.alb_cloudfront_only ? [] : ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "api" {
  count       = var.api_security_group_id == null ? 1 : 0
  name        = "badger-product-api"
  description = "Badger API tasks: port 3000 from the ALB only"
  vpc_id      = local.vpc_id

  ingress {
    description     = "API port from the load balancer"
    from_port       = 3000
    to_port         = 3000
    protocol        = "tcp"
    security_groups = [local.alb_sg_id]
  }

  # DynamoDB and SQS over HTTPS (no NAT: the task's public IP is its way out).
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ---------- Interim cluster and logs ----------

resource "aws_ecs_cluster" "interim" {
  count = var.ecs_cluster_name == null ? 1 : 0
  name  = "badger-product"
}

resource "aws_cloudwatch_log_group" "api" {
  count             = var.api_log_group_name == null ? 1 : 0
  name              = "/ecs/badger-api"
  retention_in_days = 7
}
