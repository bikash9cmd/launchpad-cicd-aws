variable "region" {
  type    = string
  default = "ap-southeast-2"
}

variable "github_owner" {
  type    = string
  default = "bikash9cmd"
}

variable "github_owner_id" {
  description = "Numeric GitHub user ID: gh api users/<owner> -q .id"
  type        = string
  default     = "202381251"
}

variable "github_repos" {
  description = "Repos allowed to deploy into this account, name => numeric repo ID (gh api repos/<owner>/<repo> -q .id)."
  type        = map(string)
  default = {
    "launchpad-cicd-aws" = "1491629599"
    "sahayak-rag-llmops" = "1491629811"
    "oncall-buddy-aws"   = "1491629992"
  }
}

variable "project_prefixes" {
  description = "IAM role name prefixes the pipeline may manage."
  type        = list(string)
  default     = ["launchpad", "sahayak", "oncall"]
}

variable "monthly_budget_usd" {
  type    = number
  default = 10
}

variable "budget_email" {
  description = "Where budget alerts go. Pass with -var or TF_VAR_budget_email; not committed."
  type        = string
}
