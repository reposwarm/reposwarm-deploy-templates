# --------------------------------------------------
# ECS Cluster + Services
# --------------------------------------------------

resource "aws_ecs_cluster" "main" {
  name = "${local.name_prefix}-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  tags = {
    Name = "${local.name_prefix}-cluster"
  }
}

# --- Security Group for ECS Tasks ---

resource "aws_security_group" "ecs_tasks" {
  name_prefix = "${local.name_prefix}-ecs-tasks-"
  description = "Security group for ECS tasks"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "HTTP from ALB"
    from_port       = 3000
    to_port         = 3000
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  ingress {
    description = "Temporal gRPC from tasks"
    from_port   = 7233
    to_port     = 7233
    protocol    = "tcp"
    self        = true
  }

  ingress {
    description = "Inter-task communication"
    from_port   = 0
    to_port     = 65535
    protocol    = "tcp"
    self        = true
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${local.name_prefix}-ecs-tasks-sg"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# --- CloudWatch Log Groups ---

resource "aws_cloudwatch_log_group" "api" {
  name              = "/ecs/${local.name_prefix}/api"
  retention_in_days = var.log_retention_days

  tags = {
    Name = "${local.name_prefix}-api-logs"
  }
}

resource "aws_cloudwatch_log_group" "worker" {
  name              = "/ecs/${local.name_prefix}/worker"
  retention_in_days = var.log_retention_days

  tags = {
    Name = "${local.name_prefix}-worker-logs"
  }
}

resource "aws_cloudwatch_log_group" "ui" {
  name              = "/ecs/${local.name_prefix}/ui"
  retention_in_days = var.log_retention_days

  tags = {
    Name = "${local.name_prefix}-ui-logs"
  }
}

resource "aws_cloudwatch_log_group" "temporal" {
  name              = "/ecs/${local.name_prefix}/temporal"
  retention_in_days = var.log_retention_days

  tags = {
    Name = "${local.name_prefix}-temporal-logs"
  }
}

resource "aws_cloudwatch_log_group" "temporal_ui" {
  name              = "/ecs/${local.name_prefix}/temporal-ui"
  retention_in_days = var.log_retention_days

  tags = {
    Name = "${local.name_prefix}-temporal-ui-logs"
  }
}

# --- Service Discovery Services ---

resource "aws_service_discovery_service" "temporal" {
  name = "temporal"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.main.id

    dns_records {
      ttl  = 10
      type = "A"
    }

    routing_policy = "MULTIVALUE"
  }

  # failure_threshold is deprecated in aws provider 6 but kept on purpose:
  # it is ForceNew, so removing it replaces this service on existing stacks.
  health_check_custom_config {
    failure_threshold = 1
  }
}

resource "aws_service_discovery_service" "temporal_ui" {
  name = "temporal-ui"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.main.id

    dns_records {
      ttl  = 10
      type = "A"
    }

    routing_policy = "MULTIVALUE"
  }

  # failure_threshold is deprecated in aws provider 6 but kept on purpose:
  # it is ForceNew, so removing it replaces this service on existing stacks.
  health_check_custom_config {
    failure_threshold = 1
  }
}

resource "aws_service_discovery_service" "api" {
  name = "api"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.main.id

    dns_records {
      ttl  = 10
      type = "A"
    }

    routing_policy = "MULTIVALUE"
  }

  # failure_threshold is deprecated in aws provider 6 but kept on purpose:
  # it is ForceNew, so removing it replaces this service on existing stacks.
  health_check_custom_config {
    failure_threshold = 1
  }
}

# ============================================================
# Temporal Server
# ============================================================

locals {
  rds_ca_bundle_url = "https://truststore.pki.rds.amazonaws.com/${var.aws_region}/${var.aws_region}-bundle.pem"
  rds_ca_file       = "/etc/temporal/config/rds-ca.pem"
}

resource "aws_ecs_task_definition" "temporal" {
  family                   = "${local.name_prefix}-temporal"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.temporal_cpu
  memory                   = var.temporal_memory
  execution_role_arn       = aws_iam_role.ecs_execution.arn

  container_definitions = jsonencode([{
    name      = "temporal"
    image     = "temporalio/auto-setup:${var.temporal_version}"
    essential = true

    # Fetch the RDS CA bundle for this region, optionally check its sha256,
    # then start as the image would. The image ships curl and sha256sum; the
    # task has outbound internet (public subnet). Any failure stops the task.
    entryPoint = ["/bin/sh", "-c"]
    command = [join(" && ", compact([
      "curl -fsS --retry 5 -o ${local.rds_ca_file} ${local.rds_ca_bundle_url}",
      var.rds_ca_bundle_sha256 == "" ? "" : "echo '${var.rds_ca_bundle_sha256}  ${local.rds_ca_file}' | sha256sum -c -",
      "exec /etc/temporal/entrypoint.sh autosetup",
    ]))]

    portMappings = [{
      containerPort = 7233
      protocol      = "tcp"
    }]

    environment = [
      { name = "DB", value = "postgres12" },
      { name = "DB_PORT", value = "5432" },
      { name = "POSTGRES_USER", value = "temporal" },
      { name = "POSTGRES_SEEDS", value = split(":", aws_db_instance.temporal.endpoint)[0] },
      # Schema setup (auto-setup.sh -> temporal-sql-tool)
      { name = "POSTGRES_TLS_ENABLED", value = "true" },
      { name = "POSTGRES_TLS_DISABLE_HOST_VERIFICATION", value = "false" },
      { name = "POSTGRES_TLS_CA_FILE", value = local.rds_ca_file },
      { name = "POSTGRES_TLS_SERVER_NAME", value = aws_db_instance.temporal.address },
      # Server persistence (config_template.yaml)
      { name = "SQL_TLS_ENABLED", value = "true" },
      { name = "SQL_TLS", value = "true" },
      { name = "SQL_CA", value = local.rds_ca_file },
      { name = "SQL_HOST_VERIFICATION", value = "true" },
      { name = "SQL_HOST_NAME", value = aws_db_instance.temporal.address },
    ]

    secrets = [
      {
        name      = "POSTGRES_PWD"
        valueFrom = aws_secretsmanager_secret.rds_password.arn
      }
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.temporal.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "temporal"
      }
    }
  }])

  tags = {
    Name = "${local.name_prefix}-temporal-task"
  }
}

resource "aws_ecs_service" "temporal" {
  name            = "${local.name_prefix}-temporal"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.temporal.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = true
  }

  service_registries {
    registry_arn = aws_service_discovery_service.temporal.arn
  }

  tags = {
    Name = "${local.name_prefix}-temporal-service"
  }
}

# ============================================================
# Temporal UI
# ============================================================

resource "aws_ecs_task_definition" "temporal_ui" {
  family                   = "${local.name_prefix}-temporal-ui"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.temporal_ui_cpu
  memory                   = var.temporal_ui_memory
  execution_role_arn       = aws_iam_role.ecs_execution.arn

  container_definitions = jsonencode([{
    name      = "temporal-ui"
    image     = "temporalio/ui:${var.temporal_ui_version}"
    essential = true

    portMappings = [{
      containerPort = 8080
      protocol      = "tcp"
    }]

    environment = [
      { name = "TEMPORAL_ADDRESS", value = "temporal.reposwarm.local:7233" },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.temporal_ui.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "temporal-ui"
      }
    }
  }])

  tags = {
    Name = "${local.name_prefix}-temporal-ui-task"
  }
}

resource "aws_ecs_service" "temporal_ui" {
  name            = "${local.name_prefix}-temporal-ui"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.temporal_ui.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = true
  }

  service_registries {
    registry_arn = aws_service_discovery_service.temporal_ui.arn
  }

  tags = {
    Name = "${local.name_prefix}-temporal-ui-service"
  }
}

# ============================================================
# API Service
# ============================================================

resource "aws_ecs_task_definition" "api" {
  family                   = "${local.name_prefix}-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.api_cpu
  memory                   = var.api_memory
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.api_task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name      = "api"
    image     = "ghcr.io/reposwarm/api:latest"
    essential = true

    portMappings = [{
      containerPort = 3000
      protocol      = "tcp"
    }]

    environment = [
      { name = "TEMPORAL_SERVER_URL", value = "temporal.reposwarm.local:7233" },
      { name = "TEMPORAL_HTTP_URL", value = "http://temporal-ui.reposwarm.local:8080" },
      { name = "TEMPORAL_NAMESPACE", value = "default" },
      { name = "AWS_REGION", value = var.aws_region },
      { name = "DYNAMODB_TABLE", value = aws_dynamodb_table.cache.name },
    ]

    secrets = [
      {
        name      = "API_BEARER_TOKEN"
        valueFrom = aws_secretsmanager_secret.api_bearer_token.arn
      }
    ]

    healthCheck = {
      command     = ["CMD-SHELL", "node -e \"fetch('http://localhost:3000/v1/health').then(r=>{if(!r.ok)process.exit(1)}).catch(()=>process.exit(1))\""]
      interval    = 30
      timeout     = 10
      retries     = 5
      startPeriod = 120
    }

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.api.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "api"
      }
    }
  }])

  tags = {
    Name = "${local.name_prefix}-api-task"
  }
}

resource "aws_ecs_service" "api" {
  name            = "${local.name_prefix}-api"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.api.arn
  desired_count   = var.api_desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = true
  }

  service_registries {
    registry_arn = aws_service_discovery_service.api.arn
  }

  # No load balancer: the ALB sends /v1 to the UI, whose proxy reaches the
  # API here, at api.reposwarm.local:3000.

  tags = {
    Name = "${local.name_prefix}-api-service"
  }
}

# ============================================================
# Worker Service
# ============================================================

locals {
  # Bug R3-9: the worker exits when Temporal's name does not resolve yet, and
  # ECS restarts it over and over (30 of 35 starts died in AWS e2e run 5). This
  # waits until TEMPORAL_SERVER_URL takes a TCP connection, for up to 10 min.
  # It uses Python from the worker image, so it needs no other image.
  worker_wait_for_temporal = <<-EOT
    import os, socket, sys, time
    host, port = os.environ["TEMPORAL_SERVER_URL"].rsplit(":", 1)
    end = time.time() + 600
    while True:
        try:
            socket.create_connection((host, int(port)), 3).close()
            print("Temporal is reachable at %s:%s" % (host, port), flush=True)
            sys.exit(0)
        except OSError as e:
            if time.time() > end:
                print("Temporal not reachable at %s:%s after 600 s: %s" % (host, port, e), flush=True)
                sys.exit(1)
            time.sleep(3)
  EOT
}

resource "aws_ecs_task_definition" "worker" {
  family                   = "${local.name_prefix}-worker"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.worker_cpu
  memory                   = var.worker_memory
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.worker_task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name      = "worker"
    image     = "ghcr.io/reposwarm/worker:latest"
    essential = true

    # Start only after the wait container below has reached Temporal (R3-9).
    dependsOn = [{ containerName = "wait-for-temporal", condition = "SUCCESS" }]

    # Fargate's maximum. ECS sends SIGTERM, then SIGKILL after this many
    # seconds (default 30). On SIGTERM the worker stops taking work, gives steps
    # in flight WORKER_SHUTDOWN_GRACE_SECONDS (default 30, at most 50), then
    # cancels them and reports them back so Temporal retries them on another
    # worker. It exits within grace + 70 s, which fits in 120.
    stopTimeout = 120

    environment = concat(
      [
        { name = "TEMPORAL_SERVER_URL", value = "temporal.reposwarm.local:7233" },
        { name = "TEMPORAL_NAMESPACE", value = "default" },
        { name = "TEMPORAL_TASK_QUEUE", value = "investigate-task-queue" },
        { name = "AWS_REGION", value = var.aws_region },
        { name = "DYNAMODB_TABLE", value = aws_dynamodb_table.cache.name },
      ],
      var.use_bedrock ? [{ name = "CLAUDE_CODE_USE_BEDROCK", value = "1" }] : []
    )

    secrets = concat(
      var.github_token != "" ? [{
        name      = "GITHUB_TOKEN"
        valueFrom = aws_secretsmanager_secret.github_token[0].arn
      }] : [],
      var.gitlab_token != "" ? [{
        name      = "GITLAB_TOKEN"
        valueFrom = aws_secretsmanager_secret.gitlab_token[0].arn
      }] : [],
      var.anthropic_api_key != "" ? [{
        name      = "ANTHROPIC_API_KEY"
        valueFrom = aws_secretsmanager_secret.anthropic_api_key[0].arn
      }] : []
    )

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.worker.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "worker"
      }
    }
    }, {
    name      = "wait-for-temporal"
    image     = "ghcr.io/reposwarm/worker:latest"
    essential = false
    command   = ["python", "-c", local.worker_wait_for_temporal]

    environment = [
      { name = "TEMPORAL_SERVER_URL", value = "temporal.reposwarm.local:7233" },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.worker.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "wait-for-temporal"
      }
    }
  }])

  tags = {
    Name = "${local.name_prefix}-worker-task"
  }
}

resource "aws_ecs_service" "worker" {
  name            = "${local.name_prefix}-worker"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.worker.arn
  desired_count   = var.worker_desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = true
  }

  # Create the worker after Temporal's service and its DNS name (R3-9). This
  # only orders creation; the wait container covers a Temporal task that is
  # still starting when a worker task starts.
  depends_on = [aws_ecs_service.temporal, aws_service_discovery_service.temporal]

  tags = {
    Name = "${local.name_prefix}-worker-service"
  }
}

# ============================================================
# UI Service
# ============================================================

resource "aws_ecs_task_definition" "ui" {
  family                   = "${local.name_prefix}-ui"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.ui_cpu
  memory                   = var.ui_memory
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.ui_task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name      = "ui"
    image     = "ghcr.io/reposwarm/ui:latest"
    essential = true

    portMappings = [{
      containerPort = 3000
      protocol      = "tcp"
    }]

    environment = [
      # gRPC host:port, used by the UI's trigger and workflow routes.
      { name = "TEMPORAL_SERVER_URL", value = "temporal.reposwarm.local:7233" },
      { name = "TEMPORAL_HTTP_URL", value = "http://temporal-ui.reposwarm.local:8080" },
      { name = "AWS_REGION", value = var.aws_region },
      { name = "DYNAMODB_CACHE_TABLE", value = aws_dynamodb_table.cache.name },
      { name = "REPOSWARM_API_URL", value = "http://api.reposwarm.local:3000" },
    ]

    secrets = [
      {
        name      = "API_BEARER_TOKEN"
        valueFrom = aws_secretsmanager_secret.api_bearer_token.arn
      }
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ui.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "ui"
      }
    }
  }])

  tags = {
    Name = "${local.name_prefix}-ui-task"
  }
}

resource "aws_ecs_service" "ui" {
  name            = "${local.name_prefix}-ui"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.ui.arn
  desired_count   = var.ui_desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.ui.arn
    container_name   = "ui"
    container_port   = 3000
  }

  # ECS refuses a target group that no listener uses yet. The UI target group
  # is the default action of the HTTP listener (no cert) or the HTTPS one.
  depends_on = [aws_lb_listener.http, aws_lb_listener.https]

  tags = {
    Name = "${local.name_prefix}-ui-service"
  }
}
