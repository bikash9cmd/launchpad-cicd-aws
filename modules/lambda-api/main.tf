# Reusable module: a Python Lambda behind an API Gateway HTTP API, released
# through a "live" alias, with logs, alarms and a dashboard.
#
# Terraform owns the INFRASTRUCTURE. The CI pipeline owns the CODE: it uploads
# new code, publishes a version and moves the alias (canary). That is why the
# function code and the alias version are in ignore_changes below; otherwise
# Terraform and the pipeline would fight over them.

locals {
  name = "${var.name}-${var.environment}"
}

data "aws_region" "current" {}

# ---------- IAM: what the function is allowed to do ----------

data "aws_iam_policy_document" "assume_lambda" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda" {
  name               = "${local.name}-lambda"
  assume_role_policy = data.aws_iam_policy_document.assume_lambda.json
}

# Only permission by default: write its own logs.
resource "aws_iam_role_policy_attachment" "logs" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Extra, app-specific permissions (e.g. Bedrock for Sahayak). Least privilege:
# callers pass exactly the statements they need.
resource "aws_iam_role_policy" "extra" {
  count  = var.attach_extra_policy ? 1 : 0 # a plain bool: count must be known at plan time
  name   = "${local.name}-extra"
  role   = aws_iam_role.lambda.id
  policy = var.extra_policy_json
}

# ---------- Function, version and alias ----------

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.name}"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "this" {
  function_name = local.name
  role          = aws_iam_role.lambda.arn
  runtime       = "python3.12"
  architectures = ["arm64"] # Graviton: about 20% cheaper than x86
  handler       = var.handler
  memory_size   = var.memory_mb
  timeout       = var.timeout_seconds
  filename      = var.package_path
  publish       = true

  environment {
    variables = merge({ APP_ENV = var.environment }, var.environment_variables)
  }

  depends_on = [aws_cloudwatch_log_group.lambda, aws_iam_role_policy_attachment.logs]

  lifecycle {
    # Code is deployed by scripts/deploy.sh, not by Terraform.
    ignore_changes = [filename, source_code_hash]
  }
}

resource "aws_lambda_alias" "live" {
  name             = "live"
  function_name    = aws_lambda_function.this.function_name
  function_version = aws_lambda_function.this.version

  lifecycle {
    # The deploy script moves the alias between versions (canary + promote).
    ignore_changes = [function_version, routing_config]
  }
}

# ---------- API Gateway HTTP API -> alias ----------

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/apigateway/${local.name}"
  retention_in_days = var.log_retention_days
}

resource "aws_apigatewayv2_api" "this" {
  name          = local.name
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "lambda" {
  api_id                 = aws_apigatewayv2_api.this.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_alias.live.invoke_arn # traffic always goes through the alias
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "default" {
  api_id    = aws_apigatewayv2_api.this.id
  route_key = "$default"
  target    = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.this.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = var.throttle_burst
    throttling_rate_limit  = var.throttle_rate
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api.arn
    format = jsonencode({
      requestId = "$context.requestId"
      ip        = "$context.identity.sourceIp"
      method    = "$context.httpMethod"
      path      = "$context.path"
      status    = "$context.status"
      latencyMs = "$context.responseLatency"
    })
  }
}

resource "aws_lambda_permission" "api" {
  statement_id  = "AllowApiGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this.function_name
  qualifier     = aws_lambda_alias.live.name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.this.execution_arn}/*/*"
}

# ---------- Alarms ----------

resource "aws_sns_topic" "alarms" {
  name = "${local.name}-alarms"
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alarm_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alarms.arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

# User-facing errors: HTTP 5xx returned by the API.
# Lesson learned in testing: FastAPI catches exceptions and returns a normal 500
# response, so Lambda's own "Errors" metric stays at 0 for application bugs.
# The 5xx count at API Gateway is what users actually experience.
resource "aws_cloudwatch_metric_alarm" "errors" {
  alarm_name          = "${local.name}-errors"
  alarm_description   = "API ${local.name} is returning HTTP 5xx errors (function ${local.name}, alias live)."
  namespace           = "AWS/ApiGateway"
  metric_name         = "5xx"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = var.error_threshold
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  dimensions = {
    ApiId = aws_apigatewayv2_api.this.id
  }
  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]
}

# Crashes, timeouts and out-of-memory: failures of the function itself.
resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  alarm_name          = "${local.name}-lambda-errors"
  alarm_description   = "Lambda ${local.name} (alias live) crashed, timed out or ran out of memory."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  dimensions = {
    FunctionName = aws_lambda_function.this.function_name
    Resource     = "${aws_lambda_function.this.function_name}:${aws_lambda_alias.live.name}"
  }
  alarm_actions = [aws_sns_topic.alarms.arn]
}

resource "aws_cloudwatch_metric_alarm" "latency" {
  alarm_name          = "${local.name}-p95-latency"
  alarm_description   = "p95 latency of ${local.name} is above ${var.latency_p95_ms} ms."
  namespace           = "AWS/Lambda"
  metric_name         = "Duration"
  extended_statistic  = "p95"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.latency_p95_ms
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions = {
    FunctionName = aws_lambda_function.this.function_name
    Resource     = "${aws_lambda_function.this.function_name}:${aws_lambda_alias.live.name}"
  }
  alarm_actions = [aws_sns_topic.alarms.arn]
}

# ---------- Dashboard ----------

resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = local.name
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title  = "Invocations and errors (live alias)"
          region = data.aws_region.current.region
          stat   = "Sum"
          period = 60
          metrics = [
            ["AWS/Lambda", "Invocations", "FunctionName", local.name, "Resource", "${local.name}:live"],
            ["AWS/Lambda", "Errors", "FunctionName", local.name, "Resource", "${local.name}:live"],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title  = "Duration p50 / p95 (ms)"
          region = data.aws_region.current.region
          period = 60
          metrics = [
            ["AWS/Lambda", "Duration", "FunctionName", local.name, "Resource", "${local.name}:live", { stat = "p50" }],
            ["AWS/Lambda", "Duration", "FunctionName", local.name, "Resource", "${local.name}:live", { stat = "p95" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title  = "API Gateway 4xx / 5xx"
          region = data.aws_region.current.region
          stat   = "Sum"
          period = 60
          metrics = [
            ["AWS/ApiGateway", "4xx", "ApiId", aws_apigatewayv2_api.this.id],
            ["AWS/ApiGateway", "5xx", "ApiId", aws_apigatewayv2_api.this.id],
          ]
        }
      },
      {
        type = "alarm", x = 12, y = 6, width = 12, height = 6
        properties = {
          title  = "Alarms"
          alarms = [aws_cloudwatch_metric_alarm.errors.arn, aws_cloudwatch_metric_alarm.lambda_errors.arn, aws_cloudwatch_metric_alarm.latency.arn]
        }
      },
    ]
  })
}
