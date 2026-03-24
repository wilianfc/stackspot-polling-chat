# stackspot-polling-chat — Documentação de Implementação

## Visão Geral

Aplicação que integra um frontend Angular com a **StackSpot Agents API** usando o padrão de **polling assíncrono**, evitando o timeout de 29 segundos do API Gateway.

### Fluxo de funcionamento

```
Usuário
  │
  ▼
Frontend Angular
  │  POST /conversa/iniciar  { mensagem, idSessao?, idAgente? }
  ▼
API Gateway (HTTP API v2)
  │
  ▼
Lambda "chat" (modo iniciar)
  │  ① grava job PENDENTE no DynamoDB
  │  ② auto-invoca a mesma Lambda de forma assíncrona (InvocationType=Event)
  │  ③ retorna imediatamente → { idConversa }   (< 1 s)
  ▼
Frontend recebe idConversa e começa polling (GET a cada 2 s)
  │
  ▼ (em paralelo, assíncrono)
Lambda "chat" (modo worker — sem requestContext)
  │  → autentica no IDM StackSpot (client_credentials)
  │  → chama POST /v1/agent/{idAgente}/chat  (timeout 290 s)
  │  → atualiza DynamoDB: situacao = CONCLUIDO | FALHA
  ▼
Frontend (polling)
  │  GET /conversa/situacao/{idConversa}
  ▼
Lambda "chat" (modo status)
  │  → lê DynamoDB e retorna o item
  ▼
Frontend exibe resposta
```

---

## Estrutura de Arquivos

```
stackspot-polling-chat/
├── IMPLEMENTACAO.md              ← este arquivo
├── backend/
│   ├── openapi.yaml              ← spec OpenAPI 3.0.1 (referência / documentação)
│   ├── lambdas/
│   │   └── chat/
│   │       └── handler.py       ← Lambda Python unificada (3 modos em 1 arquivo)
│   └── infra/
│       ├── main.tf               ← provider AWS + archive, bloco terraform
│       ├── variables.tf          ← todas as variáveis configuráveis
│       ├── locals.tf             ← tags comuns
│       ├── dynamodb.tf           ← tabela de jobs
│       ├── iam.tf                ← role, políticas e permissão APIGW
│       ├── lambda.tf             ← função Lambda + log group
│       ├── apigateway.tf         ← HTTP API v2 + stage + log group
│       ├── openapi.tftpl         ← template OpenAPI com interpolações Terraform
│       └── outputs.tf            ← url_api, tabela_jobs, funcao_chat
└── frontend/
    ├── package.json
    ├── angular.json
    ├── tsconfig.json
    ├── tsconfig.app.json
    └── src/
        ├── index.html
        ├── main.ts
        ├── styles.css
        └── app/
            ├── app.component.ts  ← shell com campos Gateway URL e ID do Agente
            ├── app.config.ts     ← provideHttpClient()
            ├── app.routes.ts
            └── stackspot-polling-chat/
                ├── stackspot-polling-chat.component.ts
                ├── stackspot-polling-chat.component.html
                └── stackspot-polling-chat.component.css
```

---

## Backend — Lambda Unificada

### Arquivo: `backend/lambdas/chat/handler.py`

Uma única Lambda com três modos de operação detectados pelo evento recebido:

| Condição do evento | Modo | Ação |
|---|---|---|
| `requestContext` presente + `POST /conversa/iniciar` | **iniciar** | Cria job no DynamoDB, auto-invoca a si mesma de forma assíncrona, retorna `idConversa` |
| `requestContext` presente + `GET /conversa/situacao/{id}` | **status** | Lê DynamoDB, retorna `situacao`, `resposta`, etc. |
| `requestContext` **ausente** | **worker** | Chama StackSpot API (até 290 s), atualiza DynamoDB com resultado |

#### Variáveis de ambiente obrigatórias

| Variável | Descrição |
|---|---|
| `TABLE_NAME` | Nome da tabela DynamoDB |
| `STACKSPOT_REALM` | Realm IDM (ex: `stackspot-freemium`) |
| `STACKSPOT_CLIENT_ID` | Client ID da credencial de serviço |
| `STACKSPOT_CLIENT_SECRET` | Client Secret da credencial de serviço |
| `STACKSPOT_AGENT_ID` | ID do agente padrão (fallback quando `idAgente` não é enviado) |

> `AWS_LAMBDA_FUNCTION_NAME` é injetada automaticamente pela runtime AWS — usada para a auto-invocação assíncrona.

#### Runtime e configuração

- **Runtime:** Python 3.13
- **Arquitetura:** arm64
- **Timeout:** 300 s (necessário para o modo worker)
- **Memória:** 256 MB (padrão, configurável)
- **Dependências:** apenas stdlib Python + `boto3` (já incluso no runtime AWS)

---

## API — Endpoints

### `POST /conversa/iniciar`

Inicia uma conversa. Retorna imediatamente sem aguardar a resposta do agente.

**Request body:**
```json
{
  "mensagem": "Como eu crio um app no STK CLI?",
  "idSessao": "uuid-da-sessao-anterior",
  "idAgente": "01JYDAKD8HJX3A8RM8D2RASRAX"
}
```

| Campo | Tipo | Obrigatório | Descrição |
|---|---|---|---|
| `mensagem` | string | ✅ | Pergunta ou instrução ao agente |
| `idSessao` | string | ❌ | ID de sessão para manter contexto (retornado em respostas anteriores) |
| `idAgente` | string | ❌ | ID do agente StackSpot; usa `STACKSPOT_AGENT_ID` se omitido |

**Response `202 Accepted`:**
```json
{
  "idConversa": "3fa85f64-5717-4562-b3fc-2c963f66afa6"
}
```

---

### `GET /conversa/situacao/{idConversa}`

Consulta o estado de processamento. Deve ser chamado em polling até `situacao` ser `CONCLUIDO` ou `FALHA`.

**Response `200 OK` — pendente:**
```json
{
  "idConversa": "3fa85f64-5717-4562-b3fc-2c963f66afa6",
  "situacao": "PENDENTE"
}
```

**Response `200 OK` — concluído:**
```json
{
  "idConversa": "3fa85f64-5717-4562-b3fc-2c963f66afa6",
  "situacao": "CONCLUIDO",
  "resposta": "Para criar um app no STK CLI, utilize o comando `stk create app`...",
  "idSessao": "uuid-da-sessao-gerado-pelo-agente",
  "concluidoEm": "2026-03-24T14:05:32.000Z"
}
```

**Response `200 OK` — falha:**
```json
{
  "idConversa": "3fa85f64-5717-4562-b3fc-2c963f66afa6",
  "situacao": "FALHA",
  "erro": "StackSpot retornou HTTP 401: Unauthorized",
  "concluidoEm": "2026-03-24T14:05:32.000Z"
}
```

| Campo `situacao` | Significado |
|---|---|
| `PENDENTE` | Worker ainda processando — continue o polling |
| `CONCLUIDO` | Resposta disponível no campo `resposta` |
| `FALHA` | Erro — detalhes no campo `erro` |

---

## DynamoDB

**Tabela:** `${project_name}-jobs`  
**Chave primária:** `idConversa` (String)  
**Billing:** PAY_PER_REQUEST  
**TTL:** atributo `ttl` (Unix timestamp) — itens expiram em 1 hora por padrão

**Campos armazenados:**

| Campo | Tipo | Descrição |
|---|---|---|
| `idConversa` | S | Chave primária (UUID) |
| `situacao` | S | `PENDENTE` / `CONCLUIDO` / `FALHA` |
| `criadoEm` | S | ISO 8601 UTC |
| `ttl` | N | Unix timestamp de expiração |
| `resposta` | S | Texto da resposta (preenchido em CONCLUIDO) |
| `idSessao` | S | ID de sessão do agente (preenchido em CONCLUIDO) |
| `erro` | S | Mensagem de erro (preenchido em FALHA) |
| `concluidoEm` | S | ISO 8601 UTC de conclusão |

---

## Infraestrutura Terraform

### Pré-requisitos

- Terraform >= 1.7
- AWS CLI configurado com permissões para criar: Lambda, API Gateway v2, DynamoDB, IAM, CloudWatch Logs
- Python 3.13 (apenas para desenvolvimento local; o runtime é gerenciado pela AWS)

### Deploy

```bash
cd stackspot-polling-chat/backend/infra

# Inicializar providers
terraform init

# Revisar o plano
terraform plan \
  -var="stackspot_client_id=SEU_CLIENT_ID" \
  -var="stackspot_client_secret=SEU_CLIENT_SECRET" \
  -var="stackspot_agent_id=SEU_AGENT_ID"

# Aplicar
terraform apply \
  -var="stackspot_client_id=SEU_CLIENT_ID" \
  -var="stackspot_client_secret=SEU_CLIENT_SECRET" \
  -var="stackspot_agent_id=SEU_AGENT_ID"
```

Após o `apply`, copie o valor do output `url_api` — ele é a URL base do API Gateway.

### Variáveis Terraform

| Variável | Padrão | Descrição |
|---|---|---|
| `aws_region` | `us-east-1` | Região AWS |
| `project_name` | `stackspot-polling-chat` | Prefixo de todos os recursos |
| `stackspot_realm` | `stackspot-freemium` | Realm IDM StackSpot |
| `stackspot_client_id` | — | **Obrigatório** |
| `stackspot_client_secret` | — | **Obrigatório** (sensitive) |
| `stackspot_agent_id` | — | **Obrigatório** |
| `lambda_timeout` | `300` | Timeout em segundos |
| `lambda_memory` | `256` | Memória em MB |
| `dynamo_ttl_horas` | `1` | Horas de retenção dos itens |
| `cors_allow_origins` | `["*"]` | Origens CORS permitidas |

### Recursos criados

| Recurso | Nome | Tipo |
|---|---|---|
| Lambda | `${project_name}-chat` | `aws_lambda_function` |
| DynamoDB | `${project_name}-jobs` | `aws_dynamodb_table` |
| API Gateway | `${project_name}-api` | `aws_apigatewayv2_api` |
| IAM Role | `${project_name}-lambda-role` | `aws_iam_role` |
| IAM Policy | `${project_name}-chat-policy` | `aws_iam_policy` |
| Log Group Lambda | `/aws/lambda/${project_name}-chat` | `aws_cloudwatch_log_group` |
| Log Group APIGW | `/aws/apigateway/${project_name}` | `aws_cloudwatch_log_group` |

### Outputs

| Output | Descrição |
|---|---|
| `url_api` | URL base do API Gateway — colar no frontend |
| `tabela_jobs` | Nome da tabela DynamoDB |
| `funcao_chat` | Nome da função Lambda |

---

## Frontend Angular

### Tecnologias

- Angular 19 (standalone components)
- `HttpClient` com `provideHttpClient()`
- `FormsModule` para two-way binding

### Executar localmente

```bash
cd stackspot-polling-chat/frontend
npm install
npm start
# Acesse: http://localhost:4200
```

### Campos da interface

| Campo | Descrição |
|---|---|
| **Gateway URL** | URL do API Gateway (output `url_api` do Terraform) |
| **ID do Agente** | ID do agente StackSpot (sobrescreve o agente padrão configurado na Lambda) |

### Comportamento do polling

- Intervalo entre consultas: **2 segundos**
- Timeout máximo de espera: **2 minutos** (120 s)
- Em caso de erro de rede durante o polling, tenta novamente no próximo ciclo
- `idSessao` é mantido automaticamente entre mensagens para preservar o contexto da conversa

### Inputs do componente `StackspotPollingChatComponent`

| Input | Tipo | Descrição |
|---|---|---|
| `gatewayUrl` | `string` | URL base do API Gateway |
| `agentId` | `string` | ID do agente (opcional, envia como `idAgente`) |
| `darkMode` | `boolean` | Habilita tema escuro |

---

## Autenticação StackSpot

A Lambda obtém um token OAuth 2.0 via **client_credentials** antes de cada chamada ao agente:

```
POST https://idm.stackspot.com/{realm}/oidc/oauth/token
Content-Type: application/x-www-form-urlencoded

grant_type=client_credentials&client_id={CLIENT_ID}&client_secret={CLIENT_SECRET}
```

O token é **cacheado em memória** no escopo do módulo (`_token_cache`, `_token_expira_em`) e reutilizado entre invocações warm da mesma instância Lambda. Uma nova requisição ao IDM só ocorre quando o token estiver a menos de 60 segundos do vencimento (`expires_in - 60`). Em invocações cold start o cache está vazio e o token é obtido normalmente.

A chamada ao agente usa o token no header `Authorization: Bearer {token}`:

```
POST https://genai-inference-app.stackspot.com/v1/agent/{idAgente}/chat
Authorization: Bearer {token}
Content-Type: application/json

{
  "streaming": false,
  "user_prompt": "...",
  "stackspot_knowledge": false,
  "return_ks_in_response": true,
  "deep_search_ks": false,
  "use_conversation": true,
  "conversation_id": "uuid-opcional"
}
```

A resposta contém:
- `message` → texto da resposta do agente
- `conversation_id` → ID da sessão para manter contexto em chamadas futuras (armazenado como `idSessao`)

---

## Decisões de Arquitetura

### Por que uma única Lambda?

- **Simplicidade:** um arquivo, um deploy, uma role IAM, um log group
- **Auto-invocação:** a Lambda invoca a si mesma de forma assíncrona usando `AWS_LAMBDA_FUNCTION_NAME` (variável injetada automaticamente pela runtime AWS), eliminando a necessidade de uma função separada para o worker
- **Detecção de modo:** ausência de `requestContext` no evento indica invocação assíncrona interna (modo worker)

### Por que polling e não WebSocket?

- O API Gateway WebSocket também tem timeout (10 minutos de idle, mas mantém conexão)
- Polling é stateless, mais simples de implementar e não requer conexão persistente
- O agente StackSpot pode levar de segundos a vários minutos; polling a cada 2 s é suficiente

### Por que HTTP API (v2) e não REST API (v1)?

- HTTP API é mais barata (~70% menos custo)
- Suporte nativo a CORS sem configuração manual por rota
- `payloadFormatVersion: "2.0"` simplifica o handler Python (sem base64 de body)

### TTL no DynamoDB

- Itens expiram automaticamente após 1 hora (configurável via `dynamo_ttl_horas`)
- Evita acúmulo de dados sem custo de operações de delete manuais

---

## Códigos-fonte Completos

### `backend/lambdas/chat/handler.py`

```python
import json
import os
import uuid
import time
import urllib.request
import urllib.parse
from datetime import datetime, timezone

import boto3

dynamo        = boto3.client('dynamodb')
lambda_client = boto3.client('lambda')

TABLE         = os.environ['TABLE_NAME']
REALM         = os.environ['STACKSPOT_REALM']
CLIENT_ID     = os.environ['STACKSPOT_CLIENT_ID']
CLIENT_SECRET = os.environ['STACKSPOT_CLIENT_SECRET']
AGENT_ID      = os.environ['STACKSPOT_AGENT_ID']

# Lambda injeta automaticamente AWS_LAMBDA_FUNCTION_NAME — usamos para auto-invocar
FUNCTION_NAME = os.environ['AWS_LAMBDA_FUNCTION_NAME']

# Cache de token OAuth — reutilizado entre invocações warm da mesma instância
_token_cache: str | None = None
_token_expira_em: float = 0.0

CORS = {
    'Content-Type'                : 'application/json',
    'Access-Control-Allow-Origin' : '*',
    'Access-Control-Allow-Headers': 'Content-Type,Authorization',
}


# ── Helpers HTTP ──────────────────────────────────────────────────────────────

def resposta(codigo: int, corpo: dict) -> dict:
    return {'statusCode': codigo, 'headers': CORS, 'body': json.dumps(corpo)}


# ── Auth ──────────────────────────────────────────────────────────────────────

def obter_token() -> str:
    global _token_cache, _token_expira_em

    # Reutiliza token se ainda válido (com margem de 60 s)
    if _token_cache and time.time() < _token_expira_em:
        return _token_cache

    data = urllib.parse.urlencode({
        'grant_type'   : 'client_credentials',
        'client_id'    : CLIENT_ID,
        'client_secret': CLIENT_SECRET,
    }).encode()

    req = urllib.request.Request(
        f'https://idm.stackspot.com/{REALM}/oidc/oauth/token',
        data   =data,
        headers={'Content-Type': 'application/x-www-form-urlencoded'},
        method ='POST',
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        payload = json.loads(resp.read())

    if 'access_token' not in payload:
        raise RuntimeError(f'Autenticação falhou: {payload}')

    _token_cache = payload['access_token']
    _token_expira_em = time.time() + payload.get('expires_in', 3600) - 60
    return _token_cache


# ── DynamoDB ──────────────────────────────────────────────────────────────────

def atualizar_conversa(id_conversa: str, campos: dict) -> None:
    nomes  = {f'#k{i}': k for i, k in enumerate(campos)}
    valores = {f':v{i}': {'S': str(v)} for i, v in enumerate(campos.values())}
    expr   = 'SET ' + ', '.join(f'#k{i} = :v{i}' for i in range(len(campos)))

    dynamo.update_item(
        TableName                =TABLE,
        Key                      ={'idConversa': {'S': id_conversa}},
        UpdateExpression         =expr,
        ExpressionAttributeNames =nomes,
        ExpressionAttributeValues=valores,
    )


# ── StackSpot API ─────────────────────────────────────────────────────────────

def chamar_agente(token: str, mensagem: str, id_sessao: str | None, id_agente: str) -> dict:
    corpo = {
        'streaming'            : False,
        'user_prompt'          : mensagem,
        'stackspot_knowledge'  : False,
        'return_ks_in_response': True,
        'deep_search_ks'       : False,
        'use_conversation'     : True,
    }
    if id_sessao:
        corpo['conversation_id'] = id_sessao

    data = json.dumps(corpo).encode()
    req  = urllib.request.Request(
        f'https://genai-inference-app.stackspot.com/v1/agent/{id_agente}/chat',
        data   =data,
        headers={
            'Content-Type' : 'application/json',
            'Authorization': f'Bearer {token}',
        },
        method='POST',
    )
    with urllib.request.urlopen(req, timeout=290) as resp:
        status  = resp.status
        conteudo = resp.read()

    if status != 200:
        raise RuntimeError(f'StackSpot retornou HTTP {status}: {conteudo.decode()}')

    return json.loads(conteudo)


# ── Rota: POST /conversa/iniciar ──────────────────────────────────────────────

def iniciar_conversa(event: dict) -> dict:
    try:
        corpo = json.loads(event.get('body') or '{}')
    except json.JSONDecodeError:
        return resposta(400, {'erro': 'Body inválido'})

    mensagem  = (corpo.get('mensagem') or '').strip()
    id_sessao = corpo.get('idSessao')
    id_agente = (corpo.get('idAgente') or '').strip() or None

    if not mensagem:
        return resposta(400, {'erro': 'mensagem é obrigatória'})

    id_conversa = str(uuid.uuid4())
    criado_em   = datetime.now(timezone.utc).isoformat()
    ttl         = int(time.time()) + 3600   # expira em 1 hora

    dynamo.put_item(
        TableName=TABLE,
        Item={
            'idConversa': {'S': id_conversa},
            'situacao'  : {'S': 'PENDENTE'},
            'criadoEm'  : {'S': criado_em},
            'ttl'       : {'N': str(ttl)},
        },
    )

    # Auto-invocação assíncrona (modo worker) — não aguarda resposta
    payload = {'idConversa': id_conversa, 'mensagem': mensagem}
    if id_sessao:
        payload['idSessao'] = id_sessao
    if id_agente:
        payload['idAgente'] = id_agente

    lambda_client.invoke(
        FunctionName  =FUNCTION_NAME,
        InvocationType='Event',
        Payload       =json.dumps(payload).encode(),
    )

    return resposta(202, {'idConversa': id_conversa})


# ── Rota: GET /conversa/situacao/{idConversa} ─────────────────────────────────

def consultar_situacao(event: dict) -> dict:
    id_conversa = (event.get('pathParameters') or {}).get('idConversa')
    if not id_conversa:
        return resposta(400, {'erro': 'idConversa ausente'})

    resultado = dynamo.get_item(
        TableName=TABLE,
        Key      ={'idConversa': {'S': id_conversa}},
    )

    item = resultado.get('Item')
    if not item:
        return resposta(404, {'erro': 'Conversa não encontrada'})

    dados = {
        'idConversa': id_conversa,
        'situacao'  : item['situacao']['S'],
    }
    for campo in ('resposta', 'idSessao', 'erro', 'concluidoEm'):
        if campo in item:
            dados[campo] = item[campo]['S']

    return resposta(200, dados)


# ── Modo worker (invocação assíncrona interna) ────────────────────────────────

def processar_conversa(event: dict) -> None:
    id_conversa = event['idConversa']
    mensagem    = event['mensagem']
    id_sessao   = event.get('idSessao')
    id_agente   = event.get('idAgente') or AGENT_ID

    try:
        token = obter_token()
        dados = chamar_agente(token, mensagem, id_sessao, id_agente)

        atualizar_conversa(id_conversa, {
            'situacao'   : 'CONCLUIDO',
            'resposta'   : dados.get('message', ''),
            'idSessao'   : dados.get('conversation_id', ''),
            'concluidoEm': datetime.now(timezone.utc).isoformat(),
        })

    except Exception as exc:  # noqa: BLE001
        atualizar_conversa(id_conversa, {
            'situacao'   : 'FALHA',
            'erro'       : str(exc),
            'concluidoEm': datetime.now(timezone.utc).isoformat(),
        })


# ── Entry point ───────────────────────────────────────────────────────────────

def handler(event, context):
    # Sem requestContext → invocação assíncrona interna (modo worker)
    if 'requestContext' not in event:
        processar_conversa(event)
        return

    http   = (event.get('requestContext') or {}).get('http', {})
    metodo = http.get('method', '')
    caminho = http.get('path', '')

    if metodo == 'OPTIONS':
        return {'statusCode': 204, 'headers': CORS, 'body': ''}

    if metodo == 'POST' and caminho == '/conversa/iniciar':
        return iniciar_conversa(event)

    if metodo == 'GET' and '/conversa/situacao/' in caminho:
        return consultar_situacao(event)

    return resposta(404, {'erro': 'Rota não encontrada'})
```

---

### `backend/infra/main.tf`

```hcl
terraform {
  required_version = ">= 1.7"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }

  # Descomente e ajuste para usar backend remoto (S3 + DynamoDB)
  # backend "s3" {
  #   bucket         = "meu-bucket-terraform-state"
  #   key            = "stackspot-polling-chat/terraform.tfstate"
  #   region         = "us-east-1"
  #   dynamodb_table = "terraform-lock"
  #   encrypt        = true
  # }
}

provider "aws" {
  region = var.aws_region
}
```

---

### `backend/infra/variables.tf`

```hcl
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
```

---

### `backend/infra/locals.tf`

```hcl
locals {
  tags = {
    Project     = var.project_name
    Environment = "production"
    ManagedBy   = "terraform"
  }
}
```

---

### `backend/infra/dynamodb.tf`

```hcl
resource "aws_dynamodb_table" "jobs" {
  name         = "${var.project_name}-jobs"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "idConversa"

  attribute {
    name = "idConversa"
    type = "S"
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }

  tags = local.tags
}
```

---

### `backend/infra/iam.tf`

```hcl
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

# ── Política: DynamoDB (leitura + escrita) + auto-invocação ───────────────────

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
```

---

### `backend/infra/lambda.tf`

```hcl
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
```

---

### `backend/infra/apigateway.tf`

```hcl
resource "aws_apigatewayv2_api" "chat" {
  name          = "${var.project_name}-api"
  protocol_type = "HTTP"
  description   = "StackSpot Chat — API assíncrona com padrão de polling"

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

resource "aws_cloudwatch_log_group" "apigw" {
  name              = "/aws/apigateway/${var.project_name}"
  retention_in_days = 30
  tags              = local.tags
}
```

---

### `backend/infra/outputs.tf`

```hcl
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
```

---

### `backend/infra/openapi.tftpl`

```yaml
openapi: "3.0.1"
info:
  title: StackSpot Chat API
  version: "1.0.0"

paths:
  /conversa/iniciar:
    post:
      operationId: iniciarConversa
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/SolicitacaoConversa'
      responses:
        "202":
          description: Solicitação aceita
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/RespostaInicio'
        "400":
          description: Requisição inválida
      x-amazon-apigateway-integration:
        type: aws_proxy
        httpMethod: POST
        uri: "${starter_invoke_arn}"
        payloadFormatVersion: "2.0"

  /conversa/situacao/{idConversa}:
    get:
      operationId: consultarSituacao
      parameters:
        - name: idConversa
          in: path
          required: true
          schema:
            type: string
      responses:
        "200":
          description: Situação atual da conversa
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/SituacaoConversa'
        "404":
          description: Conversa não encontrada
      x-amazon-apigateway-integration:
        type: aws_proxy
        httpMethod: POST
        uri: "${status_invoke_arn}"
        payloadFormatVersion: "2.0"

components:
  schemas:
    SolicitacaoConversa:
      type: object
      required: [mensagem]
      properties:
        mensagem:
          type: string
        idAgente:
          type: string
        idSessao:
          type: string

    RespostaInicio:
      type: object
      properties:
        idConversa:
          type: string

    SituacaoConversa:
      type: object
      properties:
        idConversa:
          type: string
        situacao:
          type: string
          enum: [PENDENTE, CONCLUIDO, FALHA]
        resposta:
          type: string
        idSessao:
          type: string
        erro:
          type: string
        concluidoEm:
          type: string

    Erro:
      type: object
      properties:
        erro:
          type: string
```

---

### `frontend/package.json`

```json
{
  "name": "stackspot-polling-chat",
  "version": "0.0.0",
  "scripts": {
    "ng"   : "ng",
    "start": "ng serve",
    "build": "ng build",
    "watch": "ng build --watch --configuration development"
  },
  "private": true,
  "dependencies": {
    "@angular/common"                  : "^19.2.0",
    "@angular/compiler"                : "^19.2.0",
    "@angular/core"                    : "^19.2.0",
    "@angular/forms"                   : "^19.2.0",
    "@angular/platform-browser"        : "^19.2.0",
    "@angular/platform-browser-dynamic": "^19.2.0",
    "@angular/router"                  : "^19.2.0",
    "rxjs"                             : "~7.8.0",
    "tslib"                            : "^2.3.0",
    "zone.js"                          : "~0.15.0"
  },
  "devDependencies": {
    "@angular-devkit/build-angular": "^19.2.10",
    "@angular/cli"                 : "^19.2.10",
    "@angular/compiler-cli"        : "^19.2.0",
    "typescript"                   : "~5.7.2"
  }
}
```

---

### `frontend/angular.json`

```json
{
  "$schema": "./node_modules/@angular/cli/lib/config/schema.json",
  "version": 1,
  "newProjectRoot": "projects",
  "projects": {
    "stackspot-polling-chat": {
      "projectType": "application",
      "schematics": {},
      "root": "",
      "sourceRoot": "src",
      "prefix": "app",
      "architect": {
        "build": {
          "builder": "@angular-devkit/build-angular:application",
          "options": {
            "outputPath": "dist/stackspot-polling-chat",
            "index"     : "src/index.html",
            "browser"   : "src/main.ts",
            "polyfills" : ["zone.js"],
            "tsConfig"  : "tsconfig.app.json",
            "assets"    : [],
            "styles"    : ["src/styles.css"],
            "scripts"   : []
          },
          "configurations": {
            "production": {
              "budgets": [
                { "type": "initial",           "maximumWarning": "500kB", "maximumError": "1MB" },
                { "type": "anyComponentStyle", "maximumWarning": "4kB",   "maximumError": "8kB" }
              ],
              "outputHashing": "all"
            },
            "development": {
              "optimization"   : false,
              "extractLicenses": false,
              "sourceMap"      : true
            }
          },
          "defaultConfiguration": "production"
        },
        "serve": {
          "builder": "@angular-devkit/build-angular:dev-server",
          "configurations": {
            "production" : { "buildTarget": "stackspot-polling-chat:build:production"  },
            "development": { "buildTarget": "stackspot-polling-chat:build:development" }
          },
          "defaultConfiguration": "development"
        }
      }
    }
  }
}
```

---

### `frontend/tsconfig.json`

```json
{
  "compileOnSave": false,
  "compilerOptions": {
    "outDir"                            : "./dist/out-tsc",
    "strict"                            : true,
    "noImplicitOverride"                : true,
    "noPropertyAccessFromIndexSignature": true,
    "noImplicitReturns"                 : true,
    "noFallthroughCasesInSwitch"        : true,
    "skipLibCheck"                      : true,
    "isolatedModules"                   : true,
    "esModuleInterop"                   : true,
    "experimentalDecorators"            : true,
    "moduleResolution"                  : "bundler",
    "importHelpers"                     : true,
    "target"                            : "ES2022",
    "module"                            : "ES2022",
    "lib"                               : ["ES2022", "dom"]
  },
  "angularCompilerOptions": {
    "enableI18nLegacyMessageIdFormat": false,
    "strictInjectionParameters"      : true,
    "strictInputAccessModifiers"     : true,
    "strictTemplates"                : true
  }
}
```

---

### `frontend/tsconfig.app.json`

```json
{
  "extends": "./tsconfig.json",
  "compilerOptions": {
    "outDir": "./dist/out-tsc",
    "types" : []
  },
  "files": ["src/main.ts"],
  "include": ["src/**/*.d.ts"]
}
```

---

### `frontend/src/index.html`

```html
<!doctype html>
<html lang="pt-br">
<head>
  <meta charset="utf-8">
  <title>StackSpot Polling Chat</title>
  <base href="/">
  <meta name="viewport" content="width=device-width, initial-scale=1">
</head>
<body>
  <app-root></app-root>
</body>
</html>
```

---

### `frontend/src/styles.css`

```css
html, body {
  height    : 100%;
  margin    : 0;
  padding   : 0;
  background: #f0f2f5;
  font-family: 'Inter', 'Segoe UI', Arial, sans-serif;
}
```

---

### `frontend/src/main.ts`

```typescript
import { bootstrapApplication } from '@angular/platform-browser';
import { appConfig }            from './app/app.config';
import { AppComponent }         from './app/app.component';

bootstrapApplication(AppComponent, appConfig)
  .catch(err => console.error(err));
```

---

### `frontend/src/app/app.config.ts`

```typescript
import { ApplicationConfig, provideZoneChangeDetection } from '@angular/core';
import { provideHttpClient } from '@angular/common/http';

export const appConfig: ApplicationConfig = {
  providers: [
    provideZoneChangeDetection({ eventCoalescing: true }),
    provideHttpClient(),
  ],
};
```

---

### `frontend/src/app/app.component.ts`

```typescript
import { Component } from '@angular/core';
import { CommonModule } from '@angular/common';
import { FormsModule }  from '@angular/forms';
import { StackspotPollingChatComponent } from './stackspot-polling-chat/stackspot-polling-chat.component';

@Component({
  selector  : 'app-root',
  standalone: true,
  imports   : [CommonModule, FormsModule, StackspotPollingChatComponent],
  template  : `
    <div class="app-shell">
      <div class="gateway-bar">
        <label for="gw">Gateway URL:</label>
        <input id="gw" [(ngModel)]="gatewayUrl" placeholder="https://xxxx.execute-api.us-east-1.amazonaws.com" />
      </div>
      <div class="agent-id-bar">
        <label for="aid">ID do Agente:</label>
        <input id="aid" [(ngModel)]="agentId" placeholder="cole o ID do agente aqui" />
      </div>
      <div class="chat-panel">
        <app-stackspot-polling-chat [gatewayUrl]="gatewayUrl" [agentId]="agentId"></app-stackspot-polling-chat>
      </div>
    </div>
  `,
  styles: [`
    * { box-sizing: border-box; margin: 0; padding: 0; }
    html, body, app-root { height: 100%; }
    .app-shell {
      display       : flex;
      flex-direction: column;
      height        : 100vh;
      max-width     : 800px;
      margin        : 0 auto;
      padding       : 16px;
      gap           : 0;
    }
    .gateway-bar {
      display      : flex;
      align-items  : center;
      gap          : 8px;
      padding      : 8px 12px;
      background   : #ffffff;
      border       : 1px solid #e5e7eb;
      border-bottom: none;
      border-radius: 12px 12px 0 0;
    }
    .gateway-bar label { font-size: 12px; font-weight: 600; color: #4b5563; white-space: nowrap; }
    .gateway-bar input {
      flex         : 1;
      padding      : 5px 10px;
      font-size    : 13px;
      border       : 1px solid #e5e7eb;
      border-radius: 8px;
      outline      : none;
      font-family  : monospace;
    }
    .gateway-bar input:focus { border-color: #0891b2; }
    .agent-id-bar {
      display      : flex;
      align-items  : center;
      gap          : 8px;
      padding      : 8px 12px;
      background   : #f9fafb;
      border       : 1px solid #e5e7eb;
      border-top   : none;
      border-bottom: none;
    }
    .agent-id-bar label { font-size: 12px; font-weight: 600; color: #4b5563; white-space: nowrap; }
    .agent-id-bar input {
      flex         : 1;
      padding      : 5px 10px;
      font-size    : 13px;
      border       : 1px solid #e5e7eb;
      border-radius: 8px;
      outline      : none;
      font-family  : monospace;
    }
    .agent-id-bar input:focus { border-color: #0891b2; }
    .chat-panel {
      flex         : 1;
      border       : 1px solid #e5e7eb;
      border-radius: 0 0 12px 12px;
      overflow     : hidden;
      min-height   : 0;
    }
    app-stackspot-polling-chat { height: 100%; display: block; }
  `],
})
export class AppComponent {
  gatewayUrl = '';
  agentId    = '';
}
```

---

### `frontend/src/app/stackspot-polling-chat/stackspot-polling-chat.component.ts`

```typescript
import { Component, ElementRef, ViewChild, Input, OnDestroy } from '@angular/core';
import { HttpClient, HttpHeaders }                             from '@angular/common/http';
import { firstValueFrom }                                      from 'rxjs';
import { CommonModule }                                        from '@angular/common';
import { FormsModule }                                         from '@angular/forms';

interface Message { role: 'user' | 'agent'; text: string; }

interface StartResponse  { idConversa: string; }
interface StatusResponse {
  idConversa : string;
  situacao   : 'PENDENTE' | 'CONCLUIDO' | 'FALHA';
  resposta?  : string;
  idSessao?  : string;
  erro?      : string;
}

const POLL_INTERVAL_MS = 2000;
const POLL_TIMEOUT_MS  = 120_000;

@Component({
  selector   : 'app-stackspot-polling-chat',
  standalone : true,
  imports    : [CommonModule, FormsModule],
  templateUrl: './stackspot-polling-chat.component.html',
  styleUrls  : ['./stackspot-polling-chat.component.css'],
})
export class StackspotPollingChatComponent implements OnDestroy {
  @Input() gatewayUrl = '';
  @Input() agentId    = '';
  @Input() darkMode   = false;

  messages      : Message[] = [{ role: 'agent', text: 'Olá! Como posso ajudar hoje?' }];
  input         = '';
  loading       = false;
  pollingStatus = '';
  error         : string | null = null;
  conversationId: string | null = null;

  private pollTimer: ReturnType<typeof setTimeout> | null = null;

  @ViewChild('bottomRef')    bottomRef!   : ElementRef<HTMLDivElement>;
  @ViewChild('messageInput') messageInput!: ElementRef<HTMLTextAreaElement>;

  constructor(private readonly http: HttpClient) {}

  ngOnDestroy() { this.clearPollTimer(); }

  private clearPollTimer() {
    if (this.pollTimer) { clearTimeout(this.pollTimer); this.pollTimer = null; }
  }

  scrollToBottom() {
    setTimeout(() => this.bottomRef?.nativeElement.scrollIntoView({ behavior: 'smooth' }), 50);
  }

  private startJob(userPrompt: string): Promise<StartResponse> {
    const url     = `${this.gatewayUrl}/conversa/iniciar`;
    const headers = new HttpHeaders({ 'Content-Type': 'application/json' });
    const body: Record<string, unknown> = { mensagem: userPrompt };
    if (this.conversationId) body['idSessao'] = this.conversationId;
    if (this.agentId)        body['idAgente'] = this.agentId;
    return firstValueFrom(this.http.post<StartResponse>(url, body, { headers }));
  }

  private getStatus(idConversa: string): Promise<StatusResponse> {
    const url = `${this.gatewayUrl}/conversa/situacao/${idConversa}`;
    return firstValueFrom(this.http.get<StatusResponse>(url));
  }

  private pollUntilDone(idConversa: string): Promise<StatusResponse> {
    return new Promise((resolve, reject) => {
      const startedAt = Date.now();
      let   attempt   = 0;

      const tick = async () => {
        attempt++;
        this.pollingStatus = `Aguardando resposta… (${attempt})`;

        if (Date.now() - startedAt > POLL_TIMEOUT_MS) {
          return reject(new Error('Tempo limite de espera atingido (2 min).'));
        }

        let status: StatusResponse;
        try {
          status = await this.getStatus(idConversa);
        } catch {
          this.pollTimer = setTimeout(tick, POLL_INTERVAL_MS);
          return;
        }

        if (status.situacao === 'CONCLUIDO') return resolve(status);
        if (status.situacao === 'FALHA')     return reject(new Error(status.erro ?? 'Execução falhou.'));

        this.pollTimer = setTimeout(tick, POLL_INTERVAL_MS);
      };

      this.pollTimer = setTimeout(tick, POLL_INTERVAL_MS);
    });
  }

  async handleSend() {
    if (!this.input.trim() || this.loading) return;
    this.error         = null;
    this.pollingStatus = '';
    const userText     = this.input.trim();

    this.messages.push({ role: 'user', text: userText });
    this.input   = '';
    this.loading = true;
    this.scrollToBottom();

    try {
      const { idConversa } = await this.startJob(userText);
      const result         = await this.pollUntilDone(idConversa);

      if (result.idSessao) this.conversationId = result.idSessao;
      this.messages.push({ role: 'agent', text: result.resposta ?? '(Sem resposta)' });
    } catch (e: any) {
      this.error = e.message;
      this.messages.push({ role: 'agent', text: `⚠ Erro: ${e.message}` });
    } finally {
      this.loading       = false;
      this.pollingStatus = '';
      this.clearPollTimer();
      this.scrollToBottom();
    }
  }

  handleKeyDown(e: KeyboardEvent) {
    if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); this.handleSend(); }
  }

  resetChat() {
    this.clearPollTimer();
    this.messages       = [{ role: 'agent', text: 'Olá! Como posso ajudar hoje?' }];
    this.input          = '';
    this.error          = null;
    this.pollingStatus  = '';
    this.conversationId = null;
    this.scrollToBottom();
  }

  adjustTextareaHeight() {
    const ta = this.messageInput.nativeElement;
    ta.style.height = 'auto';
    ta.style.height = `${ta.scrollHeight}px`;
  }
}
```

---

### `frontend/src/app/stackspot-polling-chat/stackspot-polling-chat.component.html`

```html
<div class="chat-container" [ngClass]="{'dark': darkMode}">

  <!-- Header -->
  <div class="chat-header">
    <span class="chat-title">StackSpot AI</span>
    <span class="api-badge">Agents API · Polling</span>
    <span *ngIf="conversationId" class="conversation-badge" [title]="conversationId">
      Conversa ativa
    </span>
  </div>

  <!-- Mensagens -->
  <div class="chat-messages">
    <div
      *ngFor="let message of messages"
      [ngClass]="['message', message.role === 'user' ? 'user-message' : 'agent-message']">
      <div class="message-header">
        <span class="message-role">{{ message.role === 'user' ? 'Você' : 'StackSpot' }}</span>
      </div>
      <div class="message-content">
        <pre class="message-text">{{ message.text }}</pre>
      </div>
    </div>

    <!-- Indicador de polling -->
    <div *ngIf="loading" class="loading-message">
      <span class="dot"></span><span class="dot"></span><span class="dot"></span>
      <span *ngIf="pollingStatus" class="polling-label">{{ pollingStatus }}</span>
    </div>

    <div #bottomRef class="bottom-ref"></div>
  </div>

  <!-- Input -->
  <div class="chat-input-container">
    <div class="chat-input-box">
      <textarea
        #messageInput
        [(ngModel)]="input"
        [disabled]="loading"
        placeholder="Enviar mensagem..."
        (keydown)="handleKeyDown($event)"
        (input)="adjustTextareaHeight()"
        rows="1"
        class="message-textarea">
      </textarea>
      <button
        class="send-button"
        (click)="handleSend()"
        [disabled]="!input.trim() || loading"
        title="Enviar (Enter)">
        <svg viewBox="0 0 24 24" fill="currentColor">
          <path d="M2.01 21 23 12 2.01 3 2 10l15 2-15 2z"/>
        </svg>
      </button>
    </div>
    <div class="chat-actions">
      <span *ngIf="conversationId" class="conversation-id-label" [title]="conversationId">
        ID: {{ conversationId }}
      </span>
      <button (click)="resetChat()" class="reset-button">Nova conversa</button>
    </div>
    <div *ngIf="error" class="error-msg">⚠ {{ error }}</div>
  </div>

</div>
```

---

### `frontend/src/app/stackspot-polling-chat/stackspot-polling-chat.component.css`

```css
:host {
  display    : block;
  font-family: 'Inter', 'Segoe UI', Arial, sans-serif;
  height     : 100%;
}

.chat-container {
  display       : flex;
  flex-direction: column;
  height        : 100%;
  background    : #f5f6fa;
  border-radius : inherit;
  overflow      : hidden;
}

.chat-header {
  display      : flex;
  align-items  : center;
  gap          : 8px;
  padding      : 10px 16px;
  background   : #ffffff;
  border-bottom: 1px solid #e5e7eb;
  flex-shrink  : 0;
}

.chat-title  { font-size: 14px; font-weight: 700; color: #1f2937; }

.api-badge {
  font-size    : 11px;
  font-weight  : 600;
  background   : #0891b2;
  color        : #ffffff;
  padding      : 2px 8px;
  border-radius: 99px;
}

.conversation-badge {
  font-size    : 11px;
  font-weight  : 600;
  background   : #d1fae5;
  color        : #065f46;
  padding      : 2px 8px;
  border-radius: 99px;
  margin-left  : auto;
}

.chat-messages {
  flex           : 1;
  overflow-y     : auto;
  padding        : 16px;
  display        : flex;
  flex-direction : column;
  gap            : 12px;
  scroll-behavior: smooth;
}

.message {
  max-width    : 85%;
  border-radius: 12px;
  padding      : 10px 14px;
  line-height  : 1.6;
  font-size    : 14px;
  box-shadow   : 0 1px 3px rgba(0,0,0,.08);
}

.user-message {
  align-self                : flex-end;
  background                : #0891b2;
  color                     : #fff;
  border-bottom-right-radius: 4px;
}

.agent-message {
  align-self               : flex-start;
  background               : #ffffff;
  color                    : #1f2937;
  border                   : 1px solid #e5e7eb;
  border-bottom-left-radius: 4px;
}

.message-header  { margin-bottom: 4px; font-size: 11px; font-weight: 700; opacity: 0.7; }
.message-content { overflow-wrap: break-word; }
.message-text    { white-space: pre-wrap; font-family: inherit; font-size: 14px; margin: 0; }

.loading-message {
  display                  : flex;
  align-items              : center;
  gap                      : 5px;
  align-self               : flex-start;
  padding                  : 10px 14px;
  background               : #ffffff;
  border                   : 1px solid #e5e7eb;
  border-radius            : 12px;
  border-bottom-left-radius: 4px;
}

.dot {
  width        : 7px;
  height       : 7px;
  border-radius: 50%;
  background   : #0891b2;
  animation    : dotPulse 1.2s ease-in-out infinite;
  flex-shrink  : 0;
}
.dot:nth-child(2) { animation-delay: .2s; }
.dot:nth-child(3) { animation-delay: .4s; }

@keyframes dotPulse {
  0%, 80%, 100% { transform: scale(0); }
  40%           { transform: scale(1); }
}

.polling-label { font-size: 11px; color: #6b7280; margin-left: 4px; font-style: italic; }
.bottom-ref    { height: 4px; }

.chat-input-container {
  padding   : 10px 14px 12px;
  background: #ffffff;
  border-top: 1px solid #e5e7eb;
  flex-shrink: 0;
}

.chat-input-box {
  display      : flex;
  align-items  : flex-end;
  gap          : 8px;
  background   : #f9fafb;
  border       : 1px solid #e5e7eb;
  border-radius: 12px;
  padding      : 6px 8px;
  transition   : border-color .15s;
}
.chat-input-box:focus-within { border-color: #0891b2; }

.message-textarea {
  flex       : 1;
  border     : none;
  outline    : none;
  background : transparent;
  font-family: inherit;
  font-size  : 14px;
  line-height: 1.5;
  resize     : none;
  min-height : 24px;
  max-height : 150px;
  overflow-y : auto;
  color      : #1f2937;
}
.message-textarea::placeholder { color: #9ca3af; }

.send-button {
  display        : inline-flex;
  align-items    : center;
  justify-content: center;
  width          : 36px;
  height         : 36px;
  background     : #0891b2;
  color          : #fff;
  border         : none;
  border-radius  : 8px;
  cursor         : pointer;
  flex-shrink    : 0;
  transition     : background .15s;
}
.send-button svg { width: 18px; height: 18px; }
.send-button:hover:not(:disabled) { background: #0e7490; }
.send-button:disabled { background: #e5e7eb; color: #9ca3af; cursor: not-allowed; }

.chat-actions {
  display        : flex;
  align-items    : center;
  justify-content: space-between;
  margin-top     : 8px;
}

.conversation-id-label {
  font-size    : 10px;
  color        : #9ca3af;
  font-family  : monospace;
  overflow     : hidden;
  text-overflow: ellipsis;
  white-space  : nowrap;
  max-width    : 260px;
}

.reset-button {
  background     : none;
  border         : none;
  cursor         : pointer;
  font-size      : 12px;
  color          : #9ca3af;
  text-decoration: underline;
  margin-left    : auto;
}
.reset-button:hover { color: #4b5563; }

.error-msg {
  margin-top   : 8px;
  font-size    : 12px;
  color        : #dc2626;
  padding      : 6px 10px;
  background   : #fef2f2;
  border-radius: 6px;
}

.dark { background: #1a1a2e; color: #ecf0f1; }
.dark .chat-header     { background: #1e2940; border-color: #0f3460; }
.dark .chat-title      { color: #ecf0f1; }
.dark .agent-message   { background: #1e2940; border-color: #0f3460; color: #ecf0f1; }
.dark .chat-input-container { background: #1e2940; border-top: 1px solid #0f3460; }
.dark .chat-input-box  { background: #161d30; border-color: #0f3460; }
.dark .message-textarea { color: #ecf0f1; }
.dark .loading-message { background: #1e2940; border-color: #0f3460; }
```
