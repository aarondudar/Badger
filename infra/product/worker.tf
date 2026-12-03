# Worker service: consumes scan jobs from SQS and processes repositories.
# Uses the same backend image as the API with a different command.

# ---------- Worker security group ----------

resource "aws_security_group" "worker" {
  name        = "badger-worker"
  description = "Badger worker: outbound access only"
  vpc_id      = local.vpc_id

  # No inbound rules: the worker receives jobs through SQS.

  egress {
    description = "Allow outbound HTTPS and AWS service access"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ---------- Worker task definition ----------

resource "aws_ecs_task_definition" "worker" {
  family                   = "badger-worker"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"

  execution_role_arn = local.lab_role_arn
  task_role_arn      = local.lab_role_arn

  container_definitions = jsonencode([{
    name      = "worker"
    image     = var.image
    essential = true

    # Override the Dockerfile's default API command.
    command = ["npm", "run", "worker"]

    environment = [
      { name = "AWS_REGION", value = var.region },
      { name = "TABLE_NAME", value = aws_dynamodb_table.scans.name },
      { name = "QUEUE_URL", value = aws_sqs_queue.jobs.url },
      { name = "BUCKET_NAME", value = local.reports_bucket },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = local.log_group
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "worker"
      }
    }
  }])
}

# ---------- Worker ECS service ----------

resource "aws_ecs_service" "worker" {
  name            = "badger-worker"
  cluster         = local.cluster_name
  task_definition = aws_ecs_task_definition.worker.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = local.subnet_ids
    security_groups  = [aws_security_group.worker.id]
    assign_public_ip = true
  }
}
