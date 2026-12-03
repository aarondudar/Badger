# Data layer: the job queue, scan records, and full reports.
# Owner: Infrastructure and data (docs/architecture.md, Ownership).
# Same resources infra/localstack/init.sh creates locally.

# Jobs received max_receive_count times without a delete (worker crashed, hung, or was
# killed) land here instead of being retried forever.
resource "aws_sqs_queue" "dlq" {
  name                      = "scan-jobs-dlq"
  message_retention_seconds = 1209600 # 14 days, time to inspect bad jobs
}

resource "aws_sqs_queue" "jobs" {
  name                       = "scan-jobs"
  visibility_timeout_seconds = var.queue_visibility_timeout
  receive_wait_time_seconds  = 20 # long polling
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })
}

# Scan records (docs/contracts.md, Scan record)
resource "aws_dynamodb_table" "scans" {
  name         = "scans"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "repo"
  range_key    = "scanId"

  attribute {
    name = "repo"
    type = "S"
  }
  attribute {
    name = "scanId"
    type = "S"
  }
  attribute {
    name = "feed"
    type = "S"
  }

  # Every scan carries feed = "all", so this index lists all repos' scans newest first
  # in one query (GET /scans/recent). One partition is fine at course scale; split it
  # by day (feed = "2026-12-03") if traffic ever makes it hot.
  global_secondary_index {
    name            = "recent"
    hash_key        = "feed"
    range_key       = "scanId"
    projection_type = "ALL"
  }
}

# Full reports. deploy.sh creates the bucket itself: after creating a bucket, Terraform's
# aws_s3_bucket reads its object lock configuration, which the Learner Lab service control
# policy explicitly denies. The bucket's settings are managed here as usual.

resource "aws_s3_bucket_public_access_block" "reports" {
  bucket                  = local.reports_bucket
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Something is failing repeatedly if jobs reach the dead-letter queue.
resource "aws_cloudwatch_metric_alarm" "dlq_not_empty" {
  alarm_name          = "badger-dlq-not-empty"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.dlq.name }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
}
