variable "region" {
  type    = string
  default = "ap-southeast-2"
}

variable "github_owner" {
  type    = string
  default = "bikash9cmd"
}

variable "github_repos" {
  description = "Repos allowed to deploy into this account."
  type        = list(string)
  default     = ["launchpad-cicd-aws", "sahayak-rag-llmops", "oncall-buddy-aws"]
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
