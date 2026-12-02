output "site_url" {
  description = "Public HTTPS address: the web page, and the API under /scan, /grade and /badge."
  value       = "https://${aws_cloudfront_distribution.web.domain_name}"
}

output "badge_url_example" {
  description = "Badge URL pattern for READMEs."
  value       = "https://${aws_cloudfront_distribution.web.domain_name}/badge/<owner>/<repo>"
}

output "alb_dns_name" {
  description = "Load balancer address (CloudFront's API origin). Only reachable directly when alb_cloudfront_only = false."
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
  value = aws_s3_bucket.web.bucket
}
