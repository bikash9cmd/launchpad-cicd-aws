# One-time account setup, shared by all three portfolio projects.
# Run once from a laptop with admin credentials:  make bootstrap
#
# Creates:
#  1. An S3 bucket for Terraform state (versioned, encrypted, private).
#  2. GitHub's OIDC identity provider, so GitHub Actions can log in to AWS
#     with short-lived tokens. No AWS access keys are stored in GitHub.
#  3. A deploy role that only the listed GitHub repos can assume.
#  4. A monthly budget alarm so a mistake cannot become a big bill.
#
# This stack keeps its own state locally (bootstrap/terraform.tfstate) because
# the state bucket does not exist until this runs (chicken and egg).

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "portfolio-platform", ManagedBy = "terraform" }
  }
}

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
}

# ---------- 1. Terraform state bucket ----------

resource "aws_s3_bucket" "tfstate" {
  bucket = "tfstate-${local.account_id}-${var.region}"
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled" # lets you recover an older state file after a mistake
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------- 2. GitHub OIDC provider ----------

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

# ---------- 3. Deploy role for GitHub Actions ----------

data "aws_iam_policy_document" "github_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Only these repositories (any branch, PR or environment) can assume the role.
    # GitHub's immutable subject format includes the numeric owner and repo IDs:
    #   repo:<owner>@<owner_id>/<repo>@<repo_id>:<ref|environment|pull_request>
    # If a repo is deleted and someone recreates one with the same name, its ID
    # differs, so it still cannot assume this role.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = [for repo, id in var.github_repos :
      "repo:${var.github_owner}@${var.github_owner_id}/${repo}@${id}:*"]
    }
  }
}

resource "aws_iam_role" "github_deploy" {
  name                 = "github-actions-deploy"
  assume_role_policy   = data.aws_iam_policy_document.github_trust.json
  max_session_duration = 3600
}

# Trade-off (explained in docs/INTERVIEW.md): PowerUserAccess covers every
# service except IAM. IAM is then granted ONLY for roles/policies whose names
# start with one of the project prefixes, so the pipeline cannot create an
# admin user or touch any other role in the account.
resource "aws_iam_role_policy_attachment" "power_user" {
  role       = aws_iam_role.github_deploy.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

data "aws_iam_policy_document" "scoped_iam" {
  statement {
    sid = "ManageProjectRolesOnly"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:UpdateRole", "iam:TagRole", "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies",
      "iam:PutRolePolicy", "iam:GetRolePolicy", "iam:DeleteRolePolicy",
      "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:ListInstanceProfilesForRole", "iam:PassRole",
    ]
    resources = [for p in var.project_prefixes : "arn:aws:iam::${local.account_id}:role/${p}-*"]
  }
}

resource "aws_iam_role_policy" "scoped_iam" {
  name   = "scoped-iam"
  role   = aws_iam_role.github_deploy.id
  policy = data.aws_iam_policy_document.scoped_iam.json
}

# ---------- 4. Budget alarm ----------

resource "aws_budgets_budget" "monthly" {
  name         = "portfolio-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 50
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_email]
  }
}
