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

run "nat_gateway_default_one_per_az" {
  command = plan

  assert {
    condition     = keys(aws_nat_gateway.main) == ["ap-south-1a", "ap-south-1b"]
    error_message = "Default must create one NAT Gateway per AZ (unchanged behaviour)"
  }

  assert {
    condition     = local.nat_az == { "ap-south-1a" = "ap-south-1a", "ap-south-1b" = "ap-south-1b" }
    error_message = "Default must route each app subnet through its own AZ's NAT"
  }
}

run "nat_gateway_single" {
  command = plan

  variables {
    single_nat = true
  }

  assert {
    condition     = keys(aws_nat_gateway.main) == ["ap-south-1a"] && keys(aws_eip.nat) == ["ap-south-1a"]
    error_message = "single_nat must create one NAT Gateway and EIP, in the first AZ"
  }

  assert {
    condition     = keys(aws_route.app_nat) == ["ap-south-1a", "ap-south-1b"]
    error_message = "Every app route table must still get a default route"
  }

  assert {
    condition     = local.nat_az == { "ap-south-1a" = "ap-south-1a", "ap-south-1b" = "ap-south-1a" }
    error_message = "single_nat must route every app subnet through the first AZ's NAT"
  }
}

run "fck_nat_default_one_per_az" {
  command = plan

  variables {
    use_fck_nat = true
  }

  assert {
    condition     = keys(module.fck_nat) == ["ap-south-1a", "ap-south-1b"]
    error_message = "Default must create one fck-nat per AZ (unchanged behaviour)"
  }

  assert {
    condition     = toset(keys(local.fck_nat_route_table_ids["ap-south-1a"])) == toset(["nat-ap-south-1a"]) && toset(keys(local.fck_nat_route_table_ids["ap-south-1b"])) == toset(["nat-ap-south-1b"])
    error_message = "Each fck-nat must manage only its own AZ's app route table, with unchanged keys"
  }
}

run "fck_nat_single" {
  command = plan

  variables {
    use_fck_nat = true
    single_nat  = true
  }

  assert {
    condition     = keys(module.fck_nat) == ["ap-south-1a"]
    error_message = "single_nat must create one fck-nat, in the first AZ"
  }

  assert {
    condition     = toset(keys(local.fck_nat_route_table_ids["ap-south-1a"])) == toset(["nat-ap-south-1a", "nat-ap-south-1b"])
    error_message = "The single fck-nat must manage every app route table"
  }
}

run "fck_nat_single_with_proxy" {
  command = plan

  variables {
    use_fck_nat         = true
    single_nat          = true
    deploy_proxy_subnet = true
  }

  assert {
    condition     = toset(keys(local.fck_nat_route_table_ids["ap-south-1a"])) == toset(["nat-ap-south-1a"])
    error_message = "With a proxy, the single fck-nat must manage only the proxy route table"
  }
}

run "single_nat_rejects_eip_for_other_az" {
  command = plan

  variables {
    single_nat             = true
    nat_eip_allocation_ids = { "ap-south-1b" = "eipalloc-0bbb" }
  }

  expect_failures = [var.nat_eip_allocation_ids]
}
