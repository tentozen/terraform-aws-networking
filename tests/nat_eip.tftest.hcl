mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
}

mock_provider "cloudinit" {}

variables {
  app_name        = "test"
  environment     = "lab"
  region          = "ap-south-1"
  vpc_cidr        = "10.0.0.0/16"
  azs             = ["ap-south-1a", "ap-south-1b"]
  internal_domain = "test.internal"
}

override_data {
  target = data.aws_eip.nat["ap-south-1a"]
  values = { public_ip = "203.0.113.10" }
}

run "nat_gateway_default_creates_eip_per_az" {
  command = plan

  assert {
    condition     = keys(aws_eip.nat) == ["ap-south-1a", "ap-south-1b"]
    error_message = "Default must create one EIP per AZ (unchanged behaviour)"
  }

  assert {
    condition     = length(data.aws_eip.nat) == 0
    error_message = "No supplied EIPs should be looked up by default"
  }
}

run "nat_gateway_uses_supplied_eip" {
  command = plan

  variables {
    nat_eip_allocation_ids = { "ap-south-1a" = "eipalloc-0aaa" }
  }

  assert {
    condition     = keys(aws_eip.nat) == ["ap-south-1b"]
    error_message = "Module must only create EIPs for AZs without a supplied allocation ID"
  }

  assert {
    condition     = aws_nat_gateway.main["ap-south-1a"].allocation_id == "eipalloc-0aaa"
    error_message = "NAT Gateway must use the supplied allocation ID"
  }

  assert {
    condition     = output.nat_public_ips["ap-south-1a"] == "203.0.113.10"
    error_message = "nat_public_ips must include supplied EIPs"
  }
}

run "fck_nat_uses_supplied_eip" {
  command = plan

  variables {
    use_fck_nat            = true
    nat_eip_allocation_ids = { "ap-south-1a" = "eipalloc-0aaa" }
  }

  assert {
    condition     = length(aws_eip.nat) == 0
    error_message = "fck-nat mode must not create EIPs"
  }

  assert {
    condition     = output.nat_public_ips == { "ap-south-1a" = "203.0.113.10" }
    error_message = "nat_public_ips must include supplied EIPs in fck-nat mode"
  }
}

run "rejects_unknown_az_key" {
  command = plan

  variables {
    nat_eip_allocation_ids = { "ap-south-1c" = "eipalloc-0ccc" }
  }

  expect_failures = [var.nat_eip_allocation_ids]
}
