# Badger stack: data layer, API and worker on ECS, web page on S3

Terraform for the Product role's AWS components (see [`docs/architecture.md`](../../docs/architecture.md), Ownership):

| Component | Resource |
|---|---|
| Load balancer | `aws_lb.api` + target group (health check `/health`) + HTTP listener |
| API service | `aws_ecs_task_definition.api` + `aws_ecs_service.api` on Fargate |
| Worker service | `aws_ecs_task_definition.worker` + `aws_ecs_service.worker` on Fargate |
| Data layer | `aws_sqs_queue.jobs` (+ `dlq`), `aws_dynamodb_table.scans`, `aws_s3_bucket.reports` |
| Web page | `aws_s3_bucket.web` with static website hosting (public read) |

## How requests flow

```
browser ──HTTP──> S3 website (index.html)
browser / README ──HTTP──> ALB ──> API tasks ──> DynamoDB, SQS ──> worker tasks ──> GitHub, DynamoDB, S3
```

The Learner Lab role is denied every CloudFront action, so this uses the fallback in [decision 0003](../../docs/decisions/0003-api-behind-cloudfront.md): everything is plain HTTP. The page is served from the S3 website endpoint, and Terraform injects `window.BADGER_API` (the ALB URL) into it on upload. `ALLOWED_ORIGINS` is the website's origin. The ALB accepts port 80 from the internet; the API tasks accept traffic from the ALB only.

`/badge/*` keeps the API's `Cache-Control: max-age=300`; the other API paths are never cached.

## Shared infrastructure

This is the only Terraform stack. The data layer (`data.tf`: SQS queue + dead-letter queue, DynamoDB table, reports bucket, DLQ alarm) is always created here. The network pieces default to the account's default VPC; the variables below let you swap in a dedicated VPC later:

| Piece | Default | To override, set |
|---|---|---|
| VPC + subnets | Account's default VPC (public subnets, no NAT) | `vpc_id`, `public_subnet_ids` |
| sg-alb, sg-api | `badger-product-alb`, `badger-product-api` | `alb_security_group_id`, `api_security_group_id` |
| ECS cluster | `badger-product` | `ecs_cluster_name` |
| Log group | `/ecs/badger-api` | `api_log_group_name` |
| ECR repo | `deploy.sh` creates `badger-backend` if missing | (same name) |
| DynamoDB `scans`, SQS `scan-jobs` (+ `-dlq`), `scan-reports-<account id>` | Created in `data.tf` | (not configurable) |

Setting a variable and re-running `deploy.sh` removes the default resource and moves the API onto the one you passed.

Learner Lab can't create IAM roles, so the task and execution roles are `LabRole`.

## Deploy

Needs `aws` (v2), `docker` and `terraform` (1.5+), and Learner Lab credentials in `~/.aws/credentials` (Learner Lab > AWS Details > AWS CLI).

1. `cp infra/product/terraform.tfvars.example infra/product/terraform.tfvars` (the defaults are fine).
2. `infra/product/deploy.sh`: builds the image, pushes it to ECR, shows the plan, and applies it after you type `yes`. It then waits for the API to become healthy.
3. Open the `Site` URL it prints.

Re-run `deploy.sh` after any code change: each commit gets its own image tag, so ECS rolls out the new version, and rolls back if it never becomes healthy.

## Check it

```sh
API=$(terraform -chdir=infra/product output -raw api_url)
curl -s $API/health
curl -s -X POST $API/scan/repo -H 'Content-Type: application/json' -d '{"repoUrl":"https://github.com/expressjs/cors"}'
curl -s $API/grade/expressjs/cors
aws logs tail /ecs/badger-api --follow
```

Scans stay `queued` if the worker isn't running: `aws logs tail /ecs/badger-api --follow --log-stream-name-prefix worker`.

## Tear down

Learner Lab budgets are small; the ALB and the API task cost money while they run.

```sh
terraform -chdir=infra/product destroy -var image=unused
aws ecr delete-repository --repository-name badger-backend --force
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
aws s3 rb s3://badger-web-$ACCOUNT --force      # deploy.sh creates the buckets, so destroy leaves them
aws s3 rb s3://scan-reports-$ACCOUNT --force
```

`destroy` also deletes the queues and the scans table. The two buckets are created by `deploy.sh` rather than Terraform (the Learner Lab service control policy denies `s3:GetBucketObjectLockConfiguration`, which Terraform reads after creating a bucket), so they are removed with `aws s3 rb` above.

## Files

| File | Contents |
|---|---|
| `api.tf` | ALB, target group, listener, task definition, ECS service |
| `worker.tf` | Worker security group, task definition, ECS service |
| `data.tf` | SQS queue + DLQ, DynamoDB table, reports bucket, DLQ alarm |
| `web.tf` | Web bucket with static website hosting, page upload |
| `shared.tf` | Lookups (LabRole, default VPC) and the interim shared resources |
| `variables.tf`, `outputs.tf`, `versions.tf` | Inputs, outputs, provider |
| `terraform.tfvars.example` | Template for your git-ignored `terraform.tfvars` |
| `deploy.sh` | Build, push, apply, wait |
| `c3x-usage.yml` | Usage estimates for the cost breakdown |
