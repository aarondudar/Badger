# 0003: Serve the API through CloudFront, on the same origin as the web page

- Status: accepted, with the fallback in effect (see Update)
- Date: 2026-12-02

## Update (2026-12-02): CloudFront unavailable in Learner Lab

The Learner Lab role (`voclabs`) is denied every CloudFront action: `CreateDistribution`, `CreateOriginAccessControl`, `GetDistribution`, `ListCachePolicies` all return `AccessDenied`, and `iam simulate-principal-policy` reports `implicitDeny`. So the fallback below is what's deployed: the page is served over HTTP from the S3 website endpoint, the browser calls the ALB directly over HTTP (no mixed content, since both are HTTP), and `ALLOWED_ORIGINS` is the website origin. Option 3 remains the design for an account where CloudFront is allowed.

## Context

`docs/architecture.md` left public API exposure open: browser and badge requests could go straight to the load balancer, or through CloudFront.

The web page is served from S3 by CloudFront over HTTPS (CloudFront's default certificate). The load balancer can only serve HTTP: HTTPS needs an ACM certificate for a domain, which Learner Lab can't provide. A page loaded over HTTPS that calls an `http://` API is blocked by the browser as mixed content, so the page could not reach an API exposed only on the load balancer.

## Options considered

1. **Browser calls the ALB directly over HTTP.** Simplest, but the HTTPS page can't call it (mixed content), unless the page is also served over HTTP, which defeats CloudFront. Badges would be served over plain HTTP.
2. **Certificate on the ALB.** Needs a domain and ACM; not available in Learner Lab.
3. **CloudFront in front of both.** One distribution with two origins: the S3 bucket for `/`, and the ALB for the API paths (`/scan/*`, `/grade/*`, `/badge/*`, `/health`). CloudFront talks to the ALB over HTTP inside AWS; viewers only see HTTPS.

## Decision

Option 3. The page and the API share one HTTPS origin (the CloudFront domain), so:

- no mixed content, and no certificate needed;
- no cross-origin requests from our own page; `ALLOWED_ORIGINS` is just the CloudFront domain;
- the page needs no API URL (`window.BADGER_API` stays unset);
- README badges are served over HTTPS and cached at the edge for the API's `max-age=300`;
- the ALB's security group can accept traffic from CloudFront's managed prefix list only, so the API has one front door.

Implemented in `infra/product/web.tf`.

## Consequences

- Every new public API route needs a CloudFront path behavior, or it falls through to S3 and returns an S3 error. The routes are listed in one place (`local.api_paths`).
- Creating or changing the distribution takes 5–15 minutes to propagate.
- If CloudFront turns out to be unavailable in Learner Lab, fall back to option 1 with the page served over HTTP, and set `alb_cloudfront_only = false`.
- `docs/architecture.md` (Open items, Public API exposure) should point here once this is accepted.
