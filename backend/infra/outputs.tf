output "url_api" {
  description = "URL base da API — use como prefixo nas chamadas do frontend"
  value       = aws_apigatewayv2_stage.chat.invoke_url
}

output "tabela_jobs" {
  description = "Nome da tabela DynamoDB onde os jobs são armazenados"
  value       = aws_dynamodb_table.jobs.name
}

output "funcao_chat" {
  description = "Nome da função Lambda unificada (iniciar, situação e worker)"
  value       = aws_lambda_function.chat.function_name
}
