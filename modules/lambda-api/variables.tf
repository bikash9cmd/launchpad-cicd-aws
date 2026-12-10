variable "name" {
  description = "Short app name, e.g. launchpad. Resources are named <name>-<environment>."
  type        = string
}

variable "environment" {
  description = "dev or prod."
  type        = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "package_path" {
  description = "Path to the zip used for the FIRST deploy only. Later code changes go through scripts/deploy.sh."
  type        = string
}

variable "handler" {
  type    = string
  default = "launchpad.main.handler"
}

variable "memory_mb" {
  type    = number
  default = 256
}

variable "timeout_seconds" {
  type    = number
  default = 10
}

variable "environment_variables" {
  description = "Extra environment variables for the function."
  type        = map(string)
  default     = {}
}

variable "attach_extra_policy" {
  description = "Set true when passing extra_policy_json. Separate bool because count can't depend on values only known after apply (e.g. an ARN inside the policy)."
  type        = bool
  default     = false
}

variable "extra_policy_json" {
  description = "Optional IAM policy JSON with extra permissions for the function."
  type        = string
  default     = null
}

variable "log_retention_days" {
  type    = number
  default = 14
}

variable "throttle_burst" {
  description = "API Gateway burst limit. Protects the AWS bill from traffic spikes."
  type        = number
  default     = 20
}

variable "throttle_rate" {
  description = "API Gateway steady requests per second."
  type        = number
  default     = 10
}

variable "error_threshold" {
  description = "HTTP 5xx responses per minute that put the errors alarm into ALARM."
  type        = number
  default     = 1
}

variable "latency_p95_ms" {
  type    = number
  default = 3000
}

variable "alarm_email" {
  description = "Email for alarm notifications. Empty = no email subscription."
  type        = string
  default     = ""
}
