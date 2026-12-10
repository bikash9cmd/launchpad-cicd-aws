output "api_url" {
  value = aws_apigatewayv2_api.this.api_endpoint
}

output "function_name" {
  value = aws_lambda_function.this.function_name
}

output "alias_name" {
  value = aws_lambda_alias.live.name
}

output "errors_alarm_name" {
  value = aws_cloudwatch_metric_alarm.errors.alarm_name
}

output "alarm_topic_arn" {
  value = aws_sns_topic.alarms.arn
}

output "log_group_name" {
  value = aws_cloudwatch_log_group.lambda.name
}

output "lambda_role_name" {
  value = aws_iam_role.lambda.name
}
