# ── Empacotamento automático do código fonte ──────────────────────────────────

data "archive_file" "chat" {
  type        = "zip"
  source_dir  = "${path.module}/../lambdas/chat"
  output_path = "${path.module}/.build/chat.zip"
}

# ── Lambda: chat (unificada) ──────────────────────────────────────────────────
# Detecta automaticamente o modo de operação pelo evento recebido:
#   • requestContext presente  → HTTP (iniciar ou consultar situação)
#   • requestContext ausente   → invocação assíncrona interna (modo worker)

resource "aws_lambda_function" "chat" {
  function_name    = "${var.project_name}-chat"
  filename         = data.archive_file.chat.output_path
  source_code_hash = data.archive_file.chat.output_base64sha256
  role             = aws_iam_role.lambda_base.arn
  handler          = "handler.handler"
  runtime          = "python3.13"
  timeout          = var.lambda_timeout   # 300s — necessário para o modo worker
  memory_size      = var.lambda_memory
  architectures    = ["arm64"]

  environment {
    variables = {
      TABLE_NAME              = aws_dynamodb_table.jobs.name
      STACKSPOT_REALM         = var.stackspot_realm
      STACKSPOT_CLIENT_ID     = var.stackspot_client_id
      STACKSPOT_CLIENT_SECRET = var.stackspot_client_secret
      STACKSPOT_AGENT_ID      = var.stackspot_agent_id
    }
  }

  tags = local.tags
}

# ── CloudWatch Log Group (retenção 30 dias) ───────────────────────────────────

resource "aws_cloudwatch_log_group" "chat" {
  name              = "/aws/lambda/${aws_lambda_function.chat.function_name}"
  retention_in_days = 30
  tags              = local.tags
}
