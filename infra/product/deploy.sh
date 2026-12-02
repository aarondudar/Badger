#!/usr/bin/env bash
# Builds the backend image, pushes it to ECR, and applies the product stack
# (API on ECS behind an ALB, web page on S3 + CloudFront).
#
# Usage, from anywhere in the repo, with Learner Lab credentials in ~/.aws/credentials:
#   infra/product/deploy.sh              # build, push, plan, then apply after you confirm
#   infra/product/deploy.sh -auto-approve
# Extra arguments are passed to `terraform apply`.
set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
REPO_NAME="${ECR_REPO:-badger-backend}" # one image for API and worker (docs/decisions/0002)

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STACK="$ROOT/infra/product"

for tool in aws docker terraform; do
  command -v "$tool" >/dev/null || { echo "Missing '$tool'. Install it and try again." >&2; exit 1; }
done

if [[ ! -f "$STACK/terraform.tfvars" ]]; then
  echo "Missing $STACK/terraform.tfvars. Copy terraform.tfvars.example and fill it in." >&2
  exit 1
fi

echo "==> Checking AWS credentials"
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)" || {
  echo "AWS credentials missing or expired. Copy them again from Learner Lab > AWS Details." >&2
  exit 1
}
REGISTRY="$ACCOUNT.dkr.ecr.$REGION.amazonaws.com"

# The ECR repository belongs to the shared stack; create it only if it isn't there yet.
if ! aws ecr describe-repositories --region "$REGION" --repository-names "$REPO_NAME" >/dev/null 2>&1; then
  echo "==> Creating ECR repository $REPO_NAME"
  aws ecr create-repository --region "$REGION" --repository-name "$REPO_NAME" >/dev/null
fi

# Tag with the commit, so every deploy is a new task definition and ECS rolls it out.
TAG="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo manual)"
if [[ -n "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ]]; then
  TAG="$TAG-dirty-$(date +%Y%m%d%H%M%S)"
fi
IMAGE="$REGISTRY/$REPO_NAME:$TAG"

echo "==> Building $IMAGE"
aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "$REGISTRY" >/dev/null
# Fargate runs x86_64 by default; --platform keeps builds on Apple Silicon compatible.
docker build --platform linux/amd64 -t "$IMAGE" "$ROOT/sast/backend"

echo "==> Pushing"
docker push "$IMAGE"

echo "==> Applying Terraform"
terraform -chdir="$STACK" init -input=false
terraform -chdir="$STACK" apply -var "image=$IMAGE" -var "region=$REGION" "$@"

CLUSTER="$(terraform -chdir="$STACK" output -raw ecs_cluster_name)"
SERVICE="$(terraform -chdir="$STACK" output -raw ecs_service_name)"
SITE="$(terraform -chdir="$STACK" output -raw site_url)"

echo "==> Waiting for the API service to become stable (a few minutes)"
aws ecs wait services-stable --region "$REGION" --cluster "$CLUSTER" --services "$SERVICE"

echo
echo "Deployed $IMAGE"
echo "Site:   $SITE"
echo "Health: $SITE/health"
echo "A new CloudFront distribution can take 5-15 minutes before the site answers."
