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
