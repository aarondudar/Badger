# Product layer, part 2: the web page on S3 static website hosting.
#
# Decision 0003 planned CloudFront in front of the page and the API, but the Learner Lab
# role is denied every CloudFront action (even cloudfront:ListCachePolicies). This is the
# fallback that decision names: the page is served over HTTP from the S3 website endpoint
# and calls the API on the load balancer directly (also HTTP, so no mixed content).
# The API allows the website's origin via ALLOWED_ORIGINS (api.tf).

# deploy.sh creates the bucket itself (see data.tf for why).

resource "aws_s3_bucket_website_configuration" "web" {
  bucket = local.web_bucket
  index_document {
    suffix = "index.html"
  }
}

# Website endpoints only serve public objects, so this bucket (and only this one) is public.
resource "aws_s3_bucket_public_access_block" "web" {
  bucket                  = local.web_bucket
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = false
  restrict_public_buckets = false
}

resource "aws_s3_bucket_policy" "web" {
  bucket = local.web_bucket
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PublicReadPage"
      Effect    = "Allow"
      Principal = "*"
      Action    = "s3:GetObject"
      Resource  = "arn:aws:s3:::${local.web_bucket}/*"
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.web]
}

locals {
  web_origin = "http://${aws_s3_bucket_website_configuration.web.website_endpoint}"
  api_url    = "http://${aws_lb.api.dns_name}"

  # frontend/index.html calls the same origin unless window.BADGER_API is set first,
  # so inject the load balancer URL ahead of the page's own script.
  index_html = replace(
    file("${path.module}/../../frontend/index.html"),
    "<head>",
    "<head>\n  <script>window.BADGER_API = '${local.api_url}';</script>",
  )
}

resource "aws_s3_object" "index" {
  bucket        = local.web_bucket
  key           = "index.html"
  content       = local.index_html
  etag          = md5(local.index_html)
  content_type  = "text/html; charset=utf-8"
  cache_control = "no-cache" # a new page shows up right after deploy
}

# The page's stylesheet and script, linked from index.html.
resource "aws_s3_object" "assets" {
  for_each = {
    "styles.css" = "text/css; charset=utf-8"
    "app.js"     = "text/javascript; charset=utf-8"
  }

  bucket        = local.web_bucket
  key           = each.key
  source        = "${path.module}/../../frontend/${each.key}"
  etag          = filemd5("${path.module}/../../frontend/${each.key}")
  content_type  = each.value
  cache_control = "no-cache"
}
