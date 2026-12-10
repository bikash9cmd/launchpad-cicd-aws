variable "region" {
  type    = string
  default = "ap-southeast-2"
}

variable "environment" {
  type = string
}

variable "package_path" {
  type    = string
  default = "../dist/package.zip"
}

variable "alarm_email" {
  type    = string
  default = ""
}
