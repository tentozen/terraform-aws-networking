terraform {
  # Cross-variable validation (nat_eip_allocation_ids); also required by fck-nat v1.6.1
  required_version = ">= 1.9"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # Required by fck-nat v1.6.1
      version = ">= 6.0"
    }
  }
}
