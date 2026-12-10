output "state_bucket" {
  value = aws_s3_bucket.tfstate.bucket
}

output "deploy_role_arn" {
  description = "Save as the AWS_ROLE_ARN variable in each GitHub repo."
  value       = aws_iam_role.github_deploy.arn
}
