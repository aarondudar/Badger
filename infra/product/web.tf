# Product layer, part 2: the web page on S3, served by CloudFront.
#
# CloudFront is the one public HTTPS address for everything: "/" serves the page from S3,
# and the API paths are forwarded to the load balancer. Because the page and the API share
# one origin, the browser makes no cross-origin or mixed-content (HTTPS page -> HTTP API)
# requests, and the page needs no API base URL. This settles the architecture's open item
# on public API exposure without a certificate, which Learner Lab can't issue.

resource "aws_s3_bucket" "web" {
  bucket        = local.web_bucket
  force_destroy = true # only holds the built page; lets `terraform destroy` empty it
}

resource "aws_s3_bucket_public_access_block" "web" {
  bucket                  = aws_s3_bucket.web.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_object" "index" {
  bucket        = aws_s3_bucket.web.id
  key           = "index.html"
  source        = "${path.module}/../../frontend/index.html"
  etag          = filemd5("${path.module}/../../frontend/index.html")
  content_type  = "text/html; charset=utf-8"
  cache_control = "no-cache" # a new page shows up right after deploy
}

resource "aws_cloudfront_origin_access_control" "web" {
  name                              = "badger-web"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# Only this distribution may read the bucket.
resource "aws_s3_bucket_policy" "web" {
  bucket = aws_s3_bucket.web.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "CloudFrontReadsPage"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.web.arn}/*"
      Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.web.arn } }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.web]
}

# AWS-managed policies, looked up by name rather than hard-coded IDs.
data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_cache_policy" "origin_headers" {
  name = "Managed-UseOriginCacheControlHeaders"
}

data "aws_cloudfront_origin_request_policy" "all_viewer" {
  name = "Managed-AllViewerExceptHostHeader"
}

locals {
  # Every API route in docs/contracts.md, plus the health check.
  # /badge/* keeps the API's Cache-Control (max-age=300); the rest are never cached.
  api_paths = {
    "/scan/*"  = data.aws_cloudfront_cache_policy.disabled.id
    "/grade/*" = data.aws_cloudfront_cache_policy.disabled.id
    "/badge/*" = data.aws_cloudfront_cache_policy.origin_headers.id
    "/health"  = data.aws_cloudfront_cache_policy.disabled.id
  }
}

resource "aws_cloudfront_distribution" "web" {
  enabled             = true
  comment             = "Badger: web page (S3) + API (ALB)"
  default_root_object = "index.html"
  price_class         = "PriceClass_100"

  origin {
    origin_id                = "web"
    domain_name              = aws_s3_bucket.web.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.web.id
  }

  origin {
    origin_id   = "api"
    domain_name = aws_lb.api.dns_name

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only" # no certificate on the ALB in Learner Lab
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  default_cache_behavior {
    target_origin_id       = "web"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = data.aws_cloudfront_cache_policy.optimized.id
    compress               = true
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.api_paths

    content {
      path_pattern             = ordered_cache_behavior.key
      target_origin_id         = "api"
      viewer_protocol_policy   = "redirect-to-https"
      allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
      cached_methods           = ["GET", "HEAD"]
      cache_policy_id          = ordered_cache_behavior.value
      origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer.id
      compress                 = true
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}
