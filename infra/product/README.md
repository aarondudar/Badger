# Product stack: API on ECS + web page on CloudFront

Terraform for the Product role's AWS components (see [`docs/architecture.md`](../../docs/architecture.md), Ownership):

| Component | Resource |
|---|---|
| Load balancer | `aws_lb.api` + target group (health check `/health`) + HTTP listener |
| API service | `aws_ecs_task_definition.api` + `aws_ecs_service.api` on Fargate |
| Web page | `aws_s3_bucket.web` (private) + `aws_cloudfront_distribution.web` |

## How requests flow

```
browser / README ──HTTPS──> CloudFront ─┬─ /                      ──> S3 (index.html)
                                        └─ /scan/* /grade/*       ──> ALB ──> API tasks ──> DynamoDB, SQS
                                           /badge/* /health
```

CloudFront is the single public HTTPS address. The page and the API share it, so the browser makes no cross-origin or mixed-content requests and the page needs no API URL. `ALLOWED_ORIGINS` is set to the CloudFront domain. By default the ALB only accepts traffic from CloudFront (`alb_cloudfront_only`).

`/badge/*` keeps the API's `Cache-Control: max-age=300`; the other API paths are never cached.

## Shared infrastructure

The VPC, security groups, ECS cluster, log group, ECR repository and data layer belong to the Infrastructure and data role. Until that stack exists, this one creates **interim** versions so the product layer can be deployed on its own:

| Shared piece | Until the shared stack exists | Afterwards, set |
|---|---|---|
| VPC + subnets | Account's default VPC (public subnets, no NAT) | `vpc_id`, `public_subnet_ids` |
| sg-alb, sg-api | `badger-product-alb`, `badger-product-api` | `alb_security_group_id`, `api_security_group_id` |
| ECS cluster | `badger-product` | `ecs_cluster_name` |
| Log group | `/ecs/badger-api` | `api_log_group_name` |
| ECR repo | `deploy.sh` creates `badger-backend` if missing | (same name) |
| DynamoDB, SQS, reports bucket | **Not created here**: always pass their names | `table_name`, `queue_url`, `reports_bucket_name` |

Setting a variable and re-running `deploy.sh` removes the interim resource and moves the API onto the shared one.

Learner Lab can't create IAM roles, so the task and execution roles are `LabRole`.

## Deploy

Needs `aws` (v2), `docker` and `terraform` (1.5+), and Learner Lab credentials in `~/.aws/credentials` (Learner Lab > AWS Details > AWS CLI).

1. The data layer must exist. To create it by hand in Learner Lab:

   ```sh
   aws dynamodb create-table --table-name scans --attribute-definitions AttributeName=repo,AttributeType=S AttributeName=scanId,AttributeType=S --key-schema AttributeName=repo,KeyType=HASH AttributeName=scanId,KeyType=RANGE --billing-mode PAY_PER_REQUEST
   aws sqs create-queue --queue-name scan-jobs
   aws s3 mb s3://badger-reports-$(aws sts get-caller-identity --query Account --output text)
   ```

2. `cp infra/product/terraform.tfvars.example infra/product/terraform.tfvars` and fill in the three names.
3. `infra/product/deploy.sh`: builds the image, pushes it to ECR, shows the plan, and applies it after you type `yes`. It then waits for the API to become healthy.
4. Open the `site_url` it prints. A new CloudFront distribution takes 5–15 minutes to start answering.

Re-run `deploy.sh` after any code change: each commit gets its own image tag, so ECS rolls out the new version, and rolls back if it never becomes healthy.

## Check it

```sh
SITE=$(terraform -chdir=infra/product output -raw site_url)
curl -s $SITE/health
curl -s -X POST $SITE/scan/repo -H 'Content-Type: application/json' -d '{"repoUrl":"https://github.com/expressjs/cors"}'
curl -s $SITE/grade/expressjs/cors
aws logs tail /ecs/badger-api --follow
```

Scans stay `queued` until the worker service is running on AWS.

## Tear down

Learner Lab budgets are small; the ALB and the API task cost money while they run.

```sh
terraform -chdir=infra/product destroy -var image=unused
aws ecr delete-repository --repository-name badger-backend --force   # only if the shared stack doesn't own it
```

The data layer isn't touched; delete it separately if you created it by hand.

## Files

| File | Contents |
|---|---|
| `api.tf` | ALB, target group, listener, task definition, ECS service |
| `web.tf` | Web bucket, CloudFront distribution and its path routing |
| `shared.tf` | Lookups (LabRole, default VPC) and the interim shared resources |
| `variables.tf`, `outputs.tf`, `versions.tf` | Inputs, outputs, provider |
| `terraform.tfvars.example` | Template for your git-ignored `terraform.tfvars` |
| `deploy.sh` | Build, push, apply, wait |
| `c3x-usage.yml` | Usage estimates for the cost breakdown |
