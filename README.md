# terraform-aws-networking

TenToZen's opinionated AWS networking module — 3-tier VPC with public, app, and data subnets, optional NAT, optional proxy subnet for transparent egress control, SSM VPC endpoints, Route53 private hosted zone, and S3 VPC endpoint.

## Requirements

| Name | Version |
|------|---------|
| Terraform | >= 1.9 |
| hashicorp/aws | >= 6.0 |

## Usage

```hcl
module "networking" {
  source = "git::git@github.com:tentozen/terraform-aws-networking.git?ref=v0.0.4"

  app_name        = "myapp"
  environment     = "prod"
  region          = "ap-south-1"
  vpc_cidr        = "10.0.0.0/16"
  azs             = ["ap-south-1a"]
  internal_domain = "myapp.internal"
}
```

### With egress proxy and SSM endpoints

```hcl
module "networking" {
  source = "git::git@github.com:tentozen/terraform-aws-networking.git?ref=v0.0.4"

  app_name               = "myapp"
  environment            = "prod"
  region                 = "ap-south-1"
  vpc_cidr               = "10.0.0.0/16"
  azs                    = ["ap-south-1a"]
  internal_domain        = "myapp.internal"
  deploy_proxy_subnet    = true
  deploy_ssm_endpoints   = true
  enable_dns_query_logging = true
}
```

The proxy instance and app→proxy route are managed separately (e.g. in an egress-proxy terraform project that reads `app_route_table_ids` via `terraform_remote_state`).

## What gets created

| Resource | Details |
|----------|---------|
| VPC | Single VPC with DNS support |
| Public subnets | /24 per AZ — ALB, NAT, public-facing services (no automatic public IPs) |
| App subnets | /20 per AZ — workloads, EKS nodes (large IP space for pods) |
| Data subnets | /24 per AZ — RDS, ElastiCache (isolated, no internet route) |
| Proxy subnets (optional) | /24 per AZ — transparent egress proxy, routes to NAT |
| Default security group | All rules removed (locked down) |
| Internet Gateway | Public subnet routing |
| NAT (optional) | Managed NAT Gateway or fck-nat (t4g.nano) per AZ, or one shared (`single_nat`) |
| Route tables | Per tier, with appropriate routing |
| S3 VPC endpoint | Gateway endpoint on all route tables |
| SSM VPC endpoints (optional) | Interface endpoints for ssm, ssmmessages, ec2messages |
| DNS query logging (optional) | Route53 Resolver query logs → CloudWatch Logs |
| Route53 private zone | Internal DNS (e.g. `myapp.internal`) |

## Variables

| Name | Type | Default | Description |
|------|------|---------|-------------|
| `app_name` | string | (required) | Application name, used in resource naming |
| `environment` | string | (required) | Environment name (e.g. prod, lab) |
| `region` | string | (required) | AWS region |
| `vpc_cidr` | string | (required) | VPC CIDR block (e.g. 10.0.0.0/16) |
| `azs` | list(string) | (required) | Availability zones. Single for non-prod, multiple for prod |
| `deploy_nat` | bool | `true` | Deploy NAT for app subnet outbound internet |
| `use_fck_nat` | bool | `false` | Use fck-nat (~$3/mo) instead of managed NAT Gateway (~$32/mo) |
| `single_nat` | bool | `false` | One NAT in the first AZ, shared by every app subnet. For non-prod multi-AZ layouts |
| `nat_eip_allocation_ids` | map(string) | `{}` | Existing EIP allocation IDs for the NAT, keyed by AZ. Keys must be in `azs` (only `azs[0]` with `single_nat`) |
| `internal_domain` | string | (required) | Internal domain for Route53 private zone |
| `deploy_proxy_subnet` | bool | `false` | Deploy a dedicated proxy subnet for transparent egress proxy |
| `deploy_ssm_endpoints` | bool | `false` | Deploy SSM VPC interface endpoints (~$22/mo per AZ) |
| `enable_dns_query_logging` | bool | `false` | Enable Route53 Resolver DNS query logging (~$0.60/million queries) |

## Outputs

| Name | Description |
|------|-------------|
| `vpc_id` | VPC ID |
| `vpc_cidr` | VPC CIDR block |
| `public_subnet_ids` | Map of AZ → public subnet ID |
| `app_subnet_ids` | Map of AZ → app subnet ID |
| `data_subnet_ids` | Map of AZ → data subnet ID |
| `proxy_subnet_ids` | Map of AZ → proxy subnet ID (empty if proxy disabled) |
| `nat_public_ips` | Map of AZ → NAT EIP (module-created or supplied; fck-nat AZs without a supplied EIP are omitted) |
| `app_route_table_ids` | Map of AZ → app route table ID |
| `private_zone_id` | Route53 private hosted zone ID |
| `internal_domain` | Internal domain name |

## Design decisions

- **3-tier subnets** — public (ingress), app (workloads), data (databases). Data tier has no internet route.
- **cidrsubnet()** — all CIDRs computed from `vpc_cidr`, no hardcoding
- **/20 for app subnet** — EKS VPC CNI assigns a real VPC IP per pod, /24 is too small
- **NAT is optional** — `deploy_nat = false` skips NAT entirely. Use `use_fck_nat = true` for a ~$3/mo alternative to the ~$32/mo managed NAT Gateway.
- **S3 VPC endpoint** — gateway endpoint attached to all route tables, no internet hop for S3 traffic
- **Private hosted zone** — internal service discovery (e.g. `grafana.myapp.internal`)
- **No automatic public IPs in public subnets** — `map_public_ip_on_launch = false` (Security Hub EC2.15). ALBs, NAT Gateways and fck-nat don't need it; an instance that needs a public IP requests one explicitly (`associate_public_ip_address = true` and/or an EIP). Upgrading from v0.0.4 or earlier: an in-place subnet change; running instances keep their IPs, only new launches are affected.
- **Default security group locked down** — all ingress and egress rules removed (Security Hub / CIS EC2.2). Anything launched without an explicit security group gets no connectivity, so always attach one. Upgrading from v0.0.4 or earlier: anything still using the default SG loses connectivity on apply. On destroy, Terraform only forgets the default SG; it doesn't restore the original rules.

### Egress proxy support

- **NAT manages the last subnet before exit** — when `deploy_proxy_subnet = true`, NAT (fck-nat or NAT Gateway) manages the proxy route table instead of the app route table. The app→proxy route is managed separately by the egress-proxy terraform.
- **Dedicated proxy subnet** — avoids routing loops. Proxy subnet routes to NAT, app subnet routes to proxy.
- **`app_route_table_ids` output** — allows the egress-proxy terraform to create the `0.0.0.0/0 → proxy ENI` route on the app route table via `terraform_remote_state`, without a round-trip back to this module.
- **Removing the proxy** — set `deploy_proxy_subnet = false`. NAT switches back to managing the app route table. Destroy the egress-proxy terraform first (removes the app→proxy route and the instance).

### Single NAT for non-prod

ALBs and RDS subnet groups need subnets in at least two AZs, so even a non-prod environment whose workloads run in one AZ ends up with `azs = [a, b]` — and, by default, two NATs (double the cost, two egress IPs).

```hcl
module "networking" {
  # ...
  azs        = ["ap-south-1a", "ap-south-1b"]
  single_nat = true
}
```

- One NAT (Gateway or fck-nat) in `azs[0]`; every app route table (and the proxy route table, if deployed) routes `0.0.0.0/0` through it.
- **Cross-AZ traffic** — egress from app subnets in other AZs crosses AZs (~$0.01/GB each way). Negligible at non-prod volume.
- **Single point of failure** — if the NAT's AZ fails, egress fails for every AZ. Use one NAT per AZ (the default) for production.
- Combine with `nat_eip_allocation_ids = { (azs[0]) = "eipalloc-..." }` for one stable egress IP.

### Static egress IPs

By default the NAT's public IP lives in this module's state: the NAT Gateway EIP is released if the VPC is rebuilt or `azs` changes, and fck-nat gets an ephemeral IP that changes whenever the instance is replaced. That's fine until a third party allowlists the IP (partner APIs, client firewalls, webhooks, SPF).

For a stable egress IP, create the EIP in its own Terraform state with `prevent_destroy` and pass the allocation ID in:

```hcl
# separate stack, e.g. network/nat-eip
resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = "myapp-prod-nat-eip-ap-south-1a" }

  lifecycle { prevent_destroy = true }
}

output "nat_eip_allocation_ids" {
  value = { "ap-south-1a" = aws_eip.nat.allocation_id }
}
```

```hcl
module "networking" {
  # ...
  nat_eip_allocation_ids = data.terraform_remote_state.nat_eip.outputs.nat_eip_allocation_ids
}
```

- **NAT Gateway** — uses the supplied EIP; the module only creates EIPs for AZs not in the map.
- **fck-nat** — the instance associates the EIP itself at boot (the fck-nat module grants the IAM permission). Adding or changing the EIP replaces the instance, so expect a brief egress outage.
- **Changing the EIP on an existing NAT Gateway** replaces the gateway. To keep an IP that's already allowlisted, move the module-created EIP into the new stack (`terraform state rm` here, `terraform import` there) instead of allocating a new one.

### SSM VPC endpoints

- **3 interface endpoints** — `ssm`, `ssmmessages`, `ec2messages`. Allows SSM access without internet. Essential when using an egress proxy (SSM breaks under transparent HTTPS interception).
- **Shared security group** — allows HTTPS (443) from VPC CIDR.
- **Private DNS enabled** — instances resolve SSM endpoints to VPC-internal IPs automatically.
- **Cost** — ~$7.30/mo per endpoint per AZ ($22/mo for all 3 in 1 AZ).
