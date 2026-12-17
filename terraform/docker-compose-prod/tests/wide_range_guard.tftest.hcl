# allowed_cidrs opens ports 80 and 443 on the VM. The plan must refuse any
# range wider than /8, as the ECS template does, unless the owner says so.
#
# The AWS provider is mocked: these runs plan only, with no credentials and
# no account.

mock_provider "aws" {}

variables {
  api_bearer_token = "test-token"
}

run "empty_list_is_allowed" {
  command = plan
  variables {
    allowed_cidrs = []
  }
}

run "one_address_is_allowed" {
  command = plan
  variables {
    allowed_cidrs = ["203.0.113.7/32"]
  }
}

run "slash_8_is_allowed" {
  command = plan
  variables {
    allowed_cidrs = ["10.0.0.0/8"]
  }
}

run "slash_7_is_refused" {
  command = plan
  variables {
    allowed_cidrs = ["10.0.0.0/7"]
  }
  expect_failures = [aws_security_group.instance]
}

run "whole_internet_is_refused" {
  command = plan
  variables {
    allowed_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [aws_security_group.instance]
}

run "two_halves_are_refused" {
  command = plan
  variables {
    allowed_cidrs = ["0.0.0.0/1", "128.0.0.0/1"]
  }
  expect_failures = [aws_security_group.instance]
}

run "one_wide_range_among_narrow_ones_is_refused" {
  command = plan
  variables {
    allowed_cidrs = ["203.0.113.7/32", "0.0.0.0/0"]
  }
  expect_failures = [aws_security_group.instance]
}

run "ipv6_whole_internet_is_refused" {
  command = plan
  variables {
    allowed_cidrs = ["::/0"]
  }
  expect_failures = [aws_security_group.instance]
}

run "whole_internet_is_allowed_when_the_owner_says_so" {
  command = plan
  variables {
    allowed_cidrs            = ["0.0.0.0/0"]
    allow_internet_open_http = true
  }
}

# SSH has its own list and its own guard (the key). It is not checked here.
run "ssh_range_is_not_checked" {
  command = plan
  variables {
    ssh_public_key    = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGtestkeytestkeytestkeytestkeytestkeytestkey test"
    ssh_allowed_cidrs = ["0.0.0.0/0"]
  }
}
