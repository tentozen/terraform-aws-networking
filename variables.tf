variable "app_name" {
  type        = string
  description = "Application name, used in resource naming"
}

variable "environment" {
  type        = string
  description = "Environment name (e.g. prod, sandbox, lab)"
}

variable "region" {
  type        = string
  description = "AWS region"
}

variable "vpc_cidr" {
  type        = string
  description = "VPC CIDR block (e.g. 10.0.0.0/16)"
}

variable "azs" {
  type        = list(string)
  description = "List of availability zones. Single for non-prod, multiple for prod."
}

variable "deploy_nat" {
  type        = bool
  default     = true
  description = "Deploy NAT for app subnet outbound internet. Disable if only using public subnet resources."
}

variable "use_fck_nat" {
  type        = bool
  default     = false
  description = "Use fck-nat (t4g.nano) instead of managed NAT Gateway. Ignored if deploy_nat = false."
}

variable "nat_eip_allocation_ids" {
  type        = map(string)
  default     = {}
  description = "Existing EIP allocation IDs to attach to the NAT, keyed by AZ. Use when the egress IP is allowlisted by a third party and must outlive the VPC. AZs without an entry get a module-created EIP (NAT Gateway) or an ephemeral public IP (fck-nat)."

  validation {
    condition     = alltrue([for az in keys(var.nat_eip_allocation_ids) : contains(var.azs, az)])
    error_message = "Every key in nat_eip_allocation_ids must be an AZ listed in var.azs."
  }

  validation {
    condition     = !var.single_nat || alltrue([for az in keys(var.nat_eip_allocation_ids) : az == var.azs[0]])
    error_message = "With single_nat = true the only NAT is in the first AZ, so nat_eip_allocation_ids may only contain var.azs[0]."
  }
}

variable "single_nat" {
  type        = bool
  default     = false
  description = "Create one NAT in the first AZ and route every app subnet through it. For non-prod multi-AZ layouts where AZ-independent egress is not required."
}

variable "internal_domain" {
  type        = string
  description = "Internal domain for Route53 private hosted zone (e.g. dojo.internal)"
}

variable "deploy_proxy_subnet" {
  type        = bool
  default     = false
  description = "Deploy a dedicated proxy subnet for transparent egress proxy. Routes to fck-nat/NAT GW."
}

variable "deploy_ssm_endpoints" {
  type        = bool
  default     = false
  description = "Deploy VPC interface endpoints for SSM (ssm, ssmmessages, ec2messages). ~$22/mo per AZ."
}

variable "enable_dns_query_logging" {
  type        = bool
  default     = false
  description = "Enable Route53 Resolver DNS query logging to CloudWatch Logs. ~$0.60/million queries."
}
