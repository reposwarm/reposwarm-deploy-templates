# --------------------------------------------------
# VPC + Subnets (no NAT gateway)
# --------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${local.name_prefix}-vpc"
  }
}

# --- Internet Gateway ---

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.name_prefix}-igw"
  }
}

# --- VPC Block Public Access exclusion (optional) ---
# If the account turns on VPC Block Public Access, the tasks cannot reach the
# internet and the ALB gets no traffic. This lets this stack's VPC only use
# its internet gateway again. Off by default.

resource "aws_vpc_block_public_access_exclusion" "main" {
  count = var.vpc_block_public_access_exclusion ? 1 : 0

  vpc_id                          = aws_vpc.main.id
  internet_gateway_exclusion_mode = "allow-bidirectional"

  tags = {
    Name = "${local.name_prefix}-bpa-exclusion"
  }
}

# --- Public Subnets ---

resource "aws_subnet" "public" {
  count = length(var.public_subnet_cidrs)

  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "${local.name_prefix}-public-${var.availability_zones[count.index]}"
    Tier = "public"
  }
}

# --- Private Subnets ---

resource "aws_subnet" "private" {
  count = length(var.private_subnet_cidrs)

  vpc_id            = aws_vpc.main.id
  cidr_block        = var.private_subnet_cidrs[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name = "${local.name_prefix}-private-${var.availability_zones[count.index]}"
    Tier = "private"
  }
}

# --- NAT Gateway (disabled for test — using public subnets with assign_public_ip) ---
# Uncomment for production deployments with private subnets

# resource "aws_eip" "nat" {
#   domain = "vpc"
#   tags = { Name = "${local.name_prefix}-nat-eip" }
# }

# resource "aws_nat_gateway" "main" {
#   allocation_id = aws_eip.nat.id
#   subnet_id     = aws_subnet.public[0].id
#   tags = { Name = "${local.name_prefix}-nat" }
#   depends_on = [aws_internet_gateway.main]
# }

# --- Route Tables ---

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "${local.name_prefix}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  count = length(aws_subnet.public)

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# No default route: the private subnets (RDS only) have no internet path.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  # route is optional+computed: leaving it out keeps old routes on stacks
  # built before this change. An explicit empty list removes them.
  route = []

  tags = {
    Name = "${local.name_prefix}-private-rt"
  }
}

resource "aws_route_table_association" "private" {
  count = length(aws_subnet.private)

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# --- Service Discovery Namespace ---

resource "aws_service_discovery_private_dns_namespace" "main" {
  name        = "reposwarm.local"
  description = "Service discovery namespace for RepoSwarm"
  vpc         = aws_vpc.main.id

  tags = {
    Name = "${local.name_prefix}-sd-namespace"
  }
}

# --- DNS Firewall (optional) ---
# Attach an existing Route 53 Resolver DNS Firewall rule group from your own
# account. Off by default.

resource "aws_route53_resolver_firewall_rule_group_association" "dns_block" {
  count = var.dns_firewall_rule_group_id == "" ? 0 : 1

  name                   = "block-rules-${aws_vpc.main.id}"
  firewall_rule_group_id = var.dns_firewall_rule_group_id
  vpc_id                 = aws_vpc.main.id
  priority               = 101
}
