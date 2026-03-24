# stackspot-polling-chat

Solução para integrar a **StackSpot Agents API** via **API Gateway + Lambda**,
eliminando o timeout de 29 s do gateway usando o padrão **async + polling**.

---

## Problema

```
Frontend → API Gateway → Lambda → StackSpot API (pode levar > 30 s)
                 ↑
         timeout de 29 s  ← FALHA
```

## Solução: Async Job + Polling

```
Frontend
  │
  ├─ POST /chat/start  ──────────→  Lambda chat-starter
  │       { jobId }  ←──────────     └─ grava PENDING no DynamoDB
  │                                  └─ invoca chat-worker (async, sem aguardar)
  │
  ├─ GET /chat/status/{jobId}  (a cada 2 s)
  │       { status: "PENDING" }           Lambda chat-worker (rodando em paralelo)
  │       { status: "PENDING" }             └─ chama StackSpot API (pode levar minutos)
  │       { status: "COMPLETED",            └─ grava COMPLETED + result no DynamoDB
  │         result: "...",
  │         conversationId: "..." }
  │
  └─ Exibe resposta
```

- **chat-starter** devolve em < 1 s → sem risco de timeout do gateway
- **chat-worker** tem `Timeout: 300 s` (Lambda direto, não passa pelo gateway)
- **Polling** no frontend a cada 2 s, com timeout de 2 min

---

## Estrutura

```
stackspot-polling-chat/
├── backend/
│   ├── template.yaml                    # AWS SAM
│   └── lambdas/
│       ├── chat-starter/index.mjs       # POST /chat/start
│       ├── chat-worker/index.mjs        # invocado async pelo starter
│       └── chat-status/index.mjs        # GET /chat/status/{jobId}
└── frontend/
    ├── package.json
    ├── angular.json
    ├── tsconfig.json / tsconfig.app.json
    └── src/
        ├── main.ts
        ├── index.html
        ├── styles.css
        └── app/
            ├── app.component.ts         # AppComponent com campo Gateway URL
            ├── app.config.ts
            └── stackspot-polling-chat/
                ├── *.component.ts       # lógica de polling
                ├── *.component.html
                └── *.component.css
```

---

## Deploy do Backend (AWS SAM)

### Pré-requisitos
- [AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/install-cliv2.html) configurado
- [AWS SAM CLI](https://docs.aws.amazon.com/serverless-application-model/latest/developerguide/install-sam-cli.html)

### Deploy

```bash
cd backend

sam build

sam deploy --guided
# Parâmetros solicitados:
#   Stack Name            : stackspot-polling-chat
#   AWS Region            : us-east-1
#   StackSpotRealm        : stackspot-freemium
#   StackSpotClientId     : <seu client_id>
#   StackSpotClientSecret : <seu client_secret>
#   StackSpotAgentId      : 01JYDAKD8HJX3A8RM8D2RASRAX
```

Após o deploy, copie o valor de `ApiUrl` exibido nos Outputs:
```
ApiUrl: https://xxxxxxxxxxxx.execute-api.us-east-1.amazonaws.com
```

---

## Executar o Frontend

```bash
cd frontend
npm install
npm start
```

Acesse http://localhost:4200, cole a `ApiUrl` no campo **Gateway URL** e envie
uma mensagem.

---

## Variáveis de ambiente das Lambdas

| Variável                  | Onde é usada    | Descrição                         |
|---------------------------|-----------------|-----------------------------------|
| `TABLE_NAME`              | todas           | Nome da tabela DynamoDB (auto)    |
| `WORKER_FUNCTION_NAME`    | chat-starter    | ARN/nome do chat-worker (auto)    |
| `STACKSPOT_REALM`         | chat-worker     | Realm IDM (ex: stackspot-freemium)|
| `STACKSPOT_CLIENT_ID`     | chat-worker     | Client ID da credencial           |
| `STACKSPOT_CLIENT_SECRET` | chat-worker     | Client Secret da credencial       |
| `STACKSPOT_AGENT_ID`      | chat-worker     | ID do agente StackSpot            |

> As credenciais ficam **apenas no chat-worker** (variáveis de ambiente Lambda /
> AWS Secrets Manager). O frontend **não** tem acesso a elas.

---

## Segurança em produção

- Substitua o `AllowOrigins: '*'` pelo domínio real da aplicação no `template.yaml`
- Adicione autenticação no API Gateway (Cognito User Pools ou Lambda Authorizer)
- Mova `CLIENT_SECRET` para o **AWS Secrets Manager** e leia via SDK no worker
