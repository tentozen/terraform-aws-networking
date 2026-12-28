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
  azs             = ["ap-south-1a"]
  internal_domain = "test.internal"
}

run "default_sg_has_no_rules" {
  command = apply

  assert {
    condition     = aws_default_security_group.default.vpc_id == aws_vpc.main.id
    error_message = "The VPC's default security group must be managed by the module"
  }

  assert {
    condition     = length(aws_default_security_group.default.ingress) == 0 && length(aws_default_security_group.default.egress) == 0
    error_message = "The default security group must have no ingress or egress rules"
  }
}
