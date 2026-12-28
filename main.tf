locals {
  tenant   = "${var.app_name}-${var.environment}"
  az_index = { for i, az in var.azs : az => i }

  # AZs that get a NAT, and which NAT each app subnet routes through
  nat_azs = var.single_nat ? { (var.azs[0]) = 0 } : local.az_index
  nat_az  = { for az in var.azs : az => var.single_nat ? var.azs[0] : az }

  # NAT manages the last subnet before exit:
  # with proxy  → proxy RT (proxy → NAT → internet)
  # without     → app RTs  (app → NAT → internet)
  fck_nat_route_table_ids = {
    for nat in keys(local.nat_azs) : nat => (
      var.deploy_proxy_subnet
      ? { "nat-${nat}" = aws_route_table.proxy[0].id }
      : { for az, owner in local.nat_az : "nat-${az}" => aws_route_table.app[az].id if owner == nat }
    )
  }
}

# =============================================================================
# VPC
# =============================================================================

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${local.tenant}-vpc" }
}

# Default SG: all rules removed, so nothing launched without an explicit SG gets connectivity
resource "aws_default_security_group" "default" {
  vpc_id  = aws_vpc.main.id
  ingress = []
  egress  = []

  tags = { Name = "${local.tenant}-default-sg-locked" }
}

# =============================================================================
# Subnets (per AZ)
# =============================================================================

resource "aws_subnet" "public" {
  for_each = local.az_index

  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, each.value)
  availability_zone       = each.key
  map_public_ip_on_launch = false # instances needing a public IP request one explicitly

  tags = { Name = "${local.tenant}-public-${each.key}" }
}

resource "aws_subnet" "app" {
  for_each = local.az_index

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 4, each.value + 1)
  availability_zone = each.key

  tags = { Name = "${local.tenant}-app-${each.key}" }
}

resource "aws_subnet" "data" {
  for_each = local.az_index

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, each.value + 128)
  availability_zone = each.key

  tags = { Name = "${local.tenant}-data-${each.key}" }
}

# =============================================================================
# Internet Gateway
# =============================================================================

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.tenant}-igw" }
}

# =============================================================================
# NAT — Gateway (default) or fck-nat (cost-conscious)
# =============================================================================

# --- EIPs — supplied via nat_eip_allocation_ids, else module-created (NAT Gateway only) ---

data "aws_eip" "nat" {
  for_each = var.deploy_nat ? var.nat_eip_allocation_ids : {}

  id = each.value
}

# --- NAT Gateway ---

resource "aws_eip" "nat" {
  for_each = var.deploy_nat && !var.use_fck_nat ? {
    for az, i in local.nat_azs : az => i if !contains(keys(var.nat_eip_allocation_ids), az)
  } : {}

  domain = "vpc"

  tags = { Name = "${local.tenant}-nat-eip-${each.key}" }
}

resource "aws_nat_gateway" "main" {
  for_each = var.deploy_nat && !var.use_fck_nat ? local.nat_azs : {}

  allocation_id = lookup(var.nat_eip_allocation_ids, each.key, try(aws_eip.nat[each.key].id, null))
  subnet_id     = aws_subnet.public[each.key].id

  depends_on = [aws_internet_gateway.main]

  tags = { Name = "${local.tenant}-nat-${each.key}" }
}

# --- fck-nat ---

module "fck_nat" {
  for_each = var.deploy_nat && var.use_fck_nat ? local.nat_azs : {}

  source = "git::https://github.com/RaJiska/terraform-aws-fck-nat.git?ref=v1.6.1"
  name   = "${local.tenant}-nat-${each.key}"

  vpc_id        = aws_vpc.main.id
  subnet_id     = aws_subnet.public[each.key].id
  instance_type = "t4g.nano"
  ha_mode       = false

  # Instance associates the EIP itself at boot; none → ephemeral public IP
  eip_allocation_ids = compact([lookup(var.nat_eip_allocation_ids, each.key, "")])

  update_route_tables = true
  route_tables_ids    = local.fck_nat_route_table_ids[each.key]

  depends_on = [aws_internet_gateway.main]

  tags = { Name = "${local.tenant}-nat-${each.key}" }
}

# =============================================================================
# Route Tables
# =============================================================================

# Public: shared, 0.0.0.0/0 -> IGW
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = "${local.tenant}-rt-public" }
}

# App: per AZ, route managed by NAT Gateway or fck-nat
resource "aws_route_table" "app" {
  for_each = local.az_index

  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.tenant}-rt-app-${each.key}" }
}

# Route managed by us for NAT Gateway (app subnet, when not using fck-nat and no proxy)
resource "aws_route" "app_nat" {
  for_each = var.deploy_nat && !var.use_fck_nat && !var.deploy_proxy_subnet ? local.az_index : {}

  route_table_id         = aws_route_table.app[each.key].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main[local.nat_az[each.key]].id
}

# Route managed by us for NAT Gateway (proxy subnet, when not using fck-nat)
resource "aws_route" "proxy_nat" {
  for_each = var.deploy_proxy_subnet && var.deploy_nat && !var.use_fck_nat ? { "proxy" = true } : {}

  route_table_id         = aws_route_table.proxy[0].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main[var.azs[0]].id
}

# Data: shared, no default route (isolated)
resource "aws_route_table" "data" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.tenant}-rt-data" }
}

# Route table associations
resource "aws_route_table_association" "public" {
  for_each = local.az_index

  subnet_id      = aws_subnet.public[each.key].id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "app" {
  for_each = local.az_index

  subnet_id      = aws_subnet.app[each.key].id
  route_table_id = aws_route_table.app[each.key].id
}

resource "aws_route_table_association" "data" {
  for_each = local.az_index

  subnet_id      = aws_subnet.data[each.key].id
  route_table_id = aws_route_table.data.id
}

# =============================================================================
# Proxy Subnet (optional — for transparent egress proxy)
# =============================================================================

resource "aws_subnet" "proxy" {
  for_each = var.deploy_proxy_subnet ? local.az_index : {}

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, each.value + 64)
  availability_zone = each.key

  tags = { Name = "${local.tenant}-proxy-${each.key}" }
}

resource "aws_route_table" "proxy" {
  count  = var.deploy_proxy_subnet ? 1 : 0
  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.tenant}-rt-proxy" }
}

resource "aws_route_table_association" "proxy" {
  for_each = var.deploy_proxy_subnet ? local.az_index : {}

  subnet_id      = aws_subnet.proxy[each.key].id
  route_table_id = aws_route_table.proxy[0].id
}

# =============================================================================
# VPC Endpoints
# =============================================================================

resource "aws_vpc_endpoint" "s3" {
  vpc_id       = aws_vpc.main.id
  service_name = "com.amazonaws.${var.region}.s3"

  route_table_ids = concat(
    [aws_route_table.public.id],
    [for rt in aws_route_table.app : rt.id],
    [aws_route_table.data.id],
    var.deploy_proxy_subnet ? [aws_route_table.proxy[0].id] : [],
  )

  tags = { Name = "${local.tenant}-s3-endpoint" }
}

# =============================================================================
# VPC Endpoints — SSM (optional)
# =============================================================================

resource "aws_security_group" "vpc_endpoints" {
  count = var.deploy_ssm_endpoints ? 1 : 0

  name        = "${local.tenant}-vpc-endpoints-sg"
  description = "Allow HTTPS from VPC for interface endpoints"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTPS from VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = { Name = "${local.tenant}-vpc-endpoints-sg" }
}

resource "aws_vpc_endpoint" "ssm" {
  for_each = var.deploy_ssm_endpoints ? toset(["ssm", "ssmmessages", "ec2messages"]) : toset([])

  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true

  subnet_ids         = [for az, subnet in aws_subnet.app : subnet.id]
  security_group_ids = [aws_security_group.vpc_endpoints[0].id]

  tags = { Name = "${local.tenant}-${each.key}-endpoint" }
}

# =============================================================================
# DNS Query Logging (optional)
# =============================================================================

resource "aws_cloudwatch_log_group" "dns_query_logs" {
  count             = var.enable_dns_query_logging ? 1 : 0
  name              = "/dns/${local.tenant}"
  retention_in_days = 30

  tags = { Name = "${local.tenant}-dns-query-logs" }
}

resource "aws_route53_resolver_query_log_config" "main" {
  count           = var.enable_dns_query_logging ? 1 : 0
  name            = "${local.tenant}-dns-query-log"
  destination_arn = aws_cloudwatch_log_group.dns_query_logs[0].arn

  tags = { Name = "${local.tenant}-dns-query-log" }
}

resource "aws_route53_resolver_query_log_config_association" "main" {
  count                        = var.enable_dns_query_logging ? 1 : 0
  resolver_query_log_config_id = aws_route53_resolver_query_log_config.main[0].id
  resource_id                  = aws_vpc.main.id
}

# =============================================================================
# Route53 Private Hosted Zone
# =============================================================================

resource "aws_route53_zone" "internal" {
  name = var.internal_domain

  vpc {
    vpc_id = aws_vpc.main.id
  }

  tags = { Name = "${local.tenant}-${var.internal_domain}" }
}
