# Root module for one environment of Launchpad.
# The same code is applied twice, once per environment, with different tfvars
# and a different state file:  dev -> envs/dev.tfvars, prod -> envs/prod.tfvars

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Partial config: bucket and key are passed at `terraform init` time
  # (see Makefile / deploy workflow), so the same code serves dev and prod.
  backend "s3" {
    use_lockfile = true # S3-native state locking, no DynamoDB table needed
    encrypt      = true
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project     = "launchpad"
      Environment = var.environment
      ManagedBy   = "terraform"
      Repo        = "bikash9cmd/launchpad-cicd-aws"
    }
  }
}

module "api" {
  source = "../modules/lambda-api"

  name         = "launchpad"
  environment  = var.environment
  package_path = var.package_path
  handler      = "launchpad.main.handler"
  alarm_email  = var.alarm_email

  environment_variables = {
    CHAOS_ENABLED = var.environment == "dev" ? "true" : "false"
  }
}
