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

run "public_subnets_do_not_assign_public_ips" {
  command = plan

  assert {
    condition     = alltrue([for s in aws_subnet.public : s.map_public_ip_on_launch == false])
    error_message = "Public subnets must not auto-assign public IPs; instances request one explicitly"
  }
}
