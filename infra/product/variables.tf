# ---------- Required ----------

variable "image" {
  description = "API container image URI, e.g. <account>.dkr.ecr.us-east-1.amazonaws.com/badger-backend:<tag>. deploy.sh sets this."
  type        = string
}

# Data layer (Infrastructure and data role). Names only: this stack never creates or changes them.
variable "table_name" {
  description = "DynamoDB scans table (docs/contracts.md, Scan record)."
  type        = string
}

variable "queue_url" {
  description = "SQS scan-jobs queue URL."
  type        = string
}

variable "reports_bucket_name" {
  description = "S3 bucket for full scan reports. The API doesn't use it, but aws/clients.js requires BUCKET_NAME at startup."
  type        = string
}

# ---------- Optional ----------

variable "region" {
  description = "AWS region. Learner Lab is us-east-1."
  type        = string
  default     = "us-east-1"
}

variable "api_task_count" {
  description = "How many API tasks run. 1 keeps Learner Lab cost down; 2 gives one per AZ."
  type        = number
  default     = 1
}

variable "lab_role_name" {
  description = "IAM role for ECS tasks. Learner Lab can't create roles, so both the task role and the execution role are LabRole."
  type        = string
  default     = "LabRole"
}

variable "web_bucket_name" {
  description = "Bucket for the web page. Null = badger-web-<account id>, which is globally unique."
  type        = string
  default     = null
}

variable "alb_cloudfront_only" {
  description = "Only accept load balancer traffic from CloudFront, so every request goes through the HTTPS site. Set false to curl the ALB directly while debugging."
  type        = bool
  default     = true
}

# ---------- Shared infrastructure (Infrastructure and data role) ----------
# Leave these null to have this stack create interim versions in the default VPC,
# so the product layer can be deployed and tested before the shared stack exists.
# Once the shared stack is up, set them to its outputs and re-apply: the interim
# resources are removed and the API moves onto the shared ones.

variable "vpc_id" {
  description = "Shared VPC. Null = the account's default VPC."
  type        = string
  default     = null
}

variable "public_subnet_ids" {
  description = "Public subnets in at least 2 AZs, for the ALB and the API tasks. Null = the default VPC's subnets."
  type        = list(string)
  default     = null
}

variable "alb_security_group_id" {
  description = "sg-alb from the shared stack (inbound 80). Null = create an interim one."
  type        = string
  default     = null
}

variable "api_security_group_id" {
  description = "sg-api from the shared stack (inbound 3000 from sg-alb only). Null = create an interim one."
  type        = string
  default     = null
}

variable "ecs_cluster_name" {
  description = "Shared ECS cluster. Null = create an interim badger-product cluster."
  type        = string
  default     = null
}

variable "api_log_group_name" {
  description = "Shared CloudWatch log group for the API. Null = create /ecs/badger-api here."
  type        = string
  default     = null
}
