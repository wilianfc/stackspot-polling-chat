# ── Role base para a Lambda ───────────────────────────────────────────────────

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda_base" {
  name               = "${var.project_name}-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda_base.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# ── Política: DynamoDB (leitura + escrita) + auto-invocação ──────────────────

data "aws_iam_policy_document" "chat" {
  statement {
    sid    = "DynamoDB"
    effect = "Allow"
    actions = [
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:GetItem",
    ]
    resources = [aws_dynamodb_table.jobs.arn]
  }

  statement {
    sid       = "AutoInvocacao"
    effect    = "Allow"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.chat.arn]
  }
}

resource "aws_iam_policy" "chat" {
  name   = "${var.project_name}-chat-policy"
  policy = data.aws_iam_policy_document.chat.json
}

resource "aws_iam_role_policy_attachment" "chat" {
  role       = aws_iam_role.lambda_base.name
  policy_arn = aws_iam_policy.chat.arn
}

# ── Permissão: API Gateway invocar a Lambda ───────────────────────────────────

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.chat.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.chat.execution_arn}/*/*"
}


# ── Política: escrita no DynamoDB (starter + worker) ─────────────────────────

data "aws_iam_policy_document" "dynamo_write" {
  statement {
    effect = "Allow"
    actions = [
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
    ]
    resources = [aws_dynamodb_table.jobs.arn]
  }
}

resource "aws_iam_policy" "dynamo_write" {
  name   = "${var.project_name}-dynamo-write"
  policy = data.aws_iam_policy_document.dynamo_write.json
}

resource "aws_iam_role_policy_attachment" "dynamo_write" {
  role       = aws_iam_role.lambda_base.name
  policy_arn = aws_iam_policy.dynamo_write.arn
}

# ── Política: leitura no DynamoDB (status) ────────────────────────────────────

data "aws_iam_policy_document" "dynamo_read" {
  statement {
    effect    = "Allow"
    actions   = ["dynamodb:GetItem"]
    resources = [aws_dynamodb_table.jobs.arn]
  }
}

resource "aws_iam_policy" "dynamo_read" {
  name   = "${var.project_name}-dynamo-read"
  policy = data.aws_iam_policy_document.dynamo_read.json
}

resource "aws_iam_role_policy_attachment" "dynamo_read" {
  role       = aws_iam_role.lambda_base.name
  policy_arn = aws_iam_policy.dynamo_read.arn
}

# ── Política: invocar o worker de forma assíncrona (starter) ─────────────────

data "aws_iam_policy_document" "invoke_worker" {
  statement {
    effect    = "Allow"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.chat_worker.arn]
  }
}

resource "aws_iam_policy" "invoke_worker" {
  name   = "${var.project_name}-invoke-worker"
  policy = data.aws_iam_policy_document.invoke_worker.json
}

resource "aws_iam_role_policy_attachment" "invoke_worker" {
  role       = aws_iam_role.lambda_base.name
  policy_arn = aws_iam_policy.invoke_worker.arn
}

# ── Permissão: API Gateway invocar o starter ──────────────────────────────────

resource "aws_lambda_permission" "apigw_starter" {
  statement_id  = "AllowAPIGatewayInvokeStarter"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.chat_starter.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.chat.execution_arn}/*/*"
}

# ── Permissão: API Gateway invocar o status ───────────────────────────────────

resource "aws_lambda_permission" "apigw_status" {
  statement_id  = "AllowAPIGatewayInvokeStatus"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.chat_status.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.chat.execution_arn}/*/*"
}
