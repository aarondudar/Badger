output "site_url" {
  description = "The web page (S3 website endpoint, HTTP)."
  value       = local.web_origin
}

output "api_url" {
  description = "The API on the load balancer (HTTP): /scan, /grade, /badge, /health."
  value       = local.api_url
}

output "badge_url_example" {
  description = "Badge URL pattern for READMEs."
  value       = "${local.api_url}/badge/<owner>/<repo>"
}

output "alb_dns_name" {
  description = "Load balancer address."
  value       = aws_lb.api.dns_name
}

output "ecs_cluster_name" {
  value = local.cluster_name
}

output "ecs_service_name" {
  value = aws_ecs_service.api.name
}

output "api_log_group" {
  value = local.log_group
}

output "web_bucket" {
  value = local.web_bucket
}

output "table_name" {
  value = aws_dynamodb_table.scans.name
}

output "queue_url" {
  value = aws_sqs_queue.jobs.url
}

output "dlq_url" {
  value = aws_sqs_queue.dlq.url
}

output "reports_bucket" {
  value = local.reports_bucket
}
