variable "aws_region" {
  description = "Região AWS onde os recursos serão criados"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefixo usado em todos os recursos"
  type        = string
  default     = "stackspot-polling-chat"
}

variable "stackspot_realm" {
  description = "Realm IDM da conta StackSpot (ex: stackspot-freemium)"
  type        = string
  default     = "stackspot-freemium"
}

variable "stackspot_client_id" {
  description = "Client ID da credencial de serviço StackSpot"
  type        = string
}

variable "stackspot_client_secret" {
  description = "Client Secret da credencial de serviço StackSpot"
  type        = string
  sensitive   = true
}

variable "stackspot_agent_id" {
  description = "ID do agente StackSpot AI"
  type        = string
}

variable "lambda_timeout" {
  description = "Timeout padrão das Lambdas em segundos"
  type        = number
  default     = 300
}

variable "lambda_memory" {
  description = "Memória das Lambdas em MB"
  type        = number
  default     = 256
}

variable "dynamo_ttl_horas" {
  description = "Horas até expirar os itens do DynamoDB via TTL"
  type        = number
  default     = 1
}

variable "cors_allow_origins" {
  description = "Origens permitidas no CORS"
  type        = list(string)
  default     = ["*"]
}
