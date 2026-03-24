# ── HTTP API Gateway ──────────────────────────────────────────────────────────
# Usa uma API do tipo HTTP (v2) com definição OpenAPI inline renderizada via
# templatefile(). As URIs das integrações Lambda são injetadas pelo Terraform.

resource "aws_apigatewayv2_api" "chat" {
  name          = "${var.project_name}-api"
  protocol_type = "HTTP"
  description   = "StackSpot Chat — API assíncrona com padrão de polling"

  # Renderiza o template OpenAPI substituindo as URIs das funções Lambda
  body = templatefile("${path.module}/openapi.tftpl", {
    starter_invoke_arn = "arn:aws:apigateway:${var.aws_region}:lambda:path/2015-03-31/functions/${aws_lambda_function.chat.arn}/invocations"
    status_invoke_arn  = "arn:aws:apigateway:${var.aws_region}:lambda:path/2015-03-31/functions/${aws_lambda_function.chat.arn}/invocations"
  })

  cors_configuration {
    allow_origins = var.cors_allow_origins
    allow_methods = ["GET", "POST", "OPTIONS"]
    allow_headers = ["content-type", "authorization"]
    max_age       = 300
  }

  tags = local.tags
}

# ── Stage padrão ($default) ───────────────────────────────────────────────────

resource "aws_apigatewayv2_stage" "chat" {
  api_id      = aws_apigatewayv2_api.chat.id
  name        = "$default"
  auto_deploy = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.apigw.arn
    format = jsonencode({
      requestId      = "$context.requestId"
      ip             = "$context.identity.sourceIp"
      requestTime    = "$context.requestTime"
      httpMethod     = "$context.httpMethod"
      routeKey       = "$context.routeKey"
      status         = "$context.status"
      responseLength = "$context.responseLength"
      errorMessage   = "$context.error.message"
    })
  }

  tags = local.tags
}

# ── Log Group do API Gateway ──────────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "apigw" {
  name              = "/aws/apigateway/${var.project_name}"
  retention_in_days = 30
  tags              = local.tags
}
