# --------------------------------------------------
# Application Load Balancer
# --------------------------------------------------

resource "aws_security_group" "alb" {
  name_prefix = "${local.name_prefix}-alb-"
  description = "Security group for RepoSwarm ALB"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTP"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = length(var.allowed_cidrs) > 0 ? var.allowed_cidrs : [var.vpc_cidr]
  }

  ingress {
    description = "HTTPS"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = length(var.allowed_cidrs) > 0 ? var.allowed_cidrs : [var.vpc_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${local.name_prefix}-alb-sg"
  }

  lifecycle {
    create_before_destroy = true

    # The ALB reaches the API through the UI proxy, which adds the API token.
    # So this security group is the only guard: refuse any range wider than
    # /8 (prefix read as a number, so /00 counts as /0; two /1 halves fail too).
    precondition {
      condition     = var.allow_internet_open_alb || alltrue([for c in var.allowed_cidrs : try(tonumber(split("/", trimspace(c))[1]), 0) >= 8])
      error_message = "allowed_cidrs contains a range wider than /8 (such as 0.0.0.0/0, ::/0 or 0.0.0.0/1). The API token is not checked at the ALB, so anyone in that range could read all data, start paid runs, create API tokens and change settings. Use narrow ranges, or set allow_internet_open_alb = true if you really mean it."
    }
  }
}

resource "aws_lb" "main" {
  name               = "${local.name_prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  enable_deletion_protection = var.alb_deletion_protection

  tags = {
    Name = "${local.name_prefix}-alb"
  }
}

# --- Target Groups ---

resource "aws_lb_target_group" "ui" {
  name        = "${local.name_prefix}-ui"
  port        = 3000
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "ip"

  health_check {
    path                = "/"
    healthy_threshold   = 2
    unhealthy_threshold = 3
    timeout             = 5
    interval            = 30
    matcher             = "200"
  }

  tags = {
    Name = "${local.name_prefix}-ui-tg"
  }
}

# --- Listeners ---
# Every path, /v1/* included, goes to the UI. The UI's own /v1 proxy adds the
# API token server-side and forwards to api.reposwarm.local:3000, so the
# browser never needs the token. Tools (the CLI) use the same <alb>/v1 URL
# with their own Bearer token; the proxy passes it through unchanged.
# Temporal UI has no auth, so it is not routed here. It stays internal at
# temporal-ui.reposwarm.local:8080 (see the temporal_ui_url output).

# HTTP listener — redirect to HTTPS if cert provided, otherwise serve directly
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = var.acm_certificate_arn != "" ? "redirect" : "forward"

    dynamic "redirect" {
      for_each = var.acm_certificate_arn != "" ? [1] : []
      content {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }

    # When no cert, forward to UI by default
    target_group_arn = var.acm_certificate_arn == "" ? aws_lb_target_group.ui.arn : null
  }
}

# HTTPS listener (only when cert is provided)
resource "aws_lb_listener" "https" {
  count = var.acm_certificate_arn != "" ? 1 : 0

  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ui.arn
  }
}
