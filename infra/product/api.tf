# Product layer, part 1: the API on ECS Fargate behind an Application Load Balancer.
# Owner: Product (docs/architecture.md, Ownership).

# ---------- Load balancer ----------

resource "aws_lb" "api" {
  name               = "badger-api"
  load_balancer_type = "application"
  subnets            = local.subnet_ids
  security_groups    = [local.alb_sg_id]

  lifecycle {
    precondition {
      condition     = length(local.subnet_ids) >= 2
      error_message = "The load balancer needs subnets in at least 2 AZs. If you set vpc_id, set public_subnet_ids too."
    }
  }
}

resource "aws_lb_target_group" "api" {
  name                 = "badger-api"
  port                 = 3000
  protocol             = "HTTP"
  target_type          = "ip" # Fargate tasks register by IP (awsvpc)
  vpc_id               = local.vpc_id
  deregistration_delay = 30

  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.api.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api.arn
  }
}

# ---------- ECS task and service ----------

resource "aws_ecs_task_definition" "api" {
  family                   = "badger-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = local.lab_role_arn # pull from ECR, write logs
  task_role_arn            = local.lab_role_arn # DynamoDB + SQS from the app

  container_definitions = jsonencode([{
    name      = "api"
    image     = var.image
    essential = true
    # Same image as the worker (docs/decisions/0002); the default CMD is the API.
    command      = ["npm", "start"]
    portMappings = [{ containerPort = 3000, protocol = "tcp" }]

    environment = [
      { name = "PORT", value = "3000" },
      { name = "AWS_REGION", value = var.region },
      { name = "TABLE_NAME", value = var.table_name },
      { name = "QUEUE_URL", value = var.queue_url },
      { name = "BUCKET_NAME", value = var.reports_bucket_name },
      # The page and the API share the CloudFront origin, so this is the only browser origin.
      { name = "ALLOWED_ORIGINS", value = "https://${aws_cloudfront_distribution.web.domain_name}" },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = local.log_group
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "api"
      }
    }
  }])
}

resource "aws_ecs_service" "api" {
  name                              = "badger-api"
  cluster                           = local.cluster_name
  task_definition                   = aws_ecs_task_definition.api.arn
  desired_count                     = var.api_task_count
  launch_type                       = "FARGATE"
  health_check_grace_period_seconds = 60

  network_configuration {
    subnets          = local.subnet_ids
    security_groups  = [local.api_sg_id]
    assign_public_ip = true # no NAT gateway: the public IP is how tasks reach DynamoDB, SQS and ECR
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "api"
    container_port   = 3000
  }

  # Roll back automatically if a new image never becomes healthy.
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  depends_on = [aws_lb_listener.http]
}
