import { Component, ElementRef, ViewChild, Input, OnDestroy } from '@angular/core';
import { HttpClient, HttpHeaders }                             from '@angular/common/http';
import { firstValueFrom }                                      from 'rxjs';
import { CommonModule }                                        from '@angular/common';
import { FormsModule }                                         from '@angular/forms';

interface Message { role: 'user' | 'agent'; text: string; }

interface StartResponse  { idConversa: string; }
interface StatusResponse {
  idConversa     : string;
  situacao       : 'PENDENTE' | 'CONCLUIDO' | 'FALHA';
  resposta?      : string;
  idSessao?      : string;
  erro?          : string;
}

const POLL_INTERVAL_MS = 2000;
const POLL_TIMEOUT_MS  = 120_000;   // 2 min — bem acima do limite do Lambda (300s)

@Component({
  selector  : 'app-stackspot-polling-chat',
  standalone: true,
  imports   : [CommonModule, FormsModule],
  templateUrl: './stackspot-polling-chat.component.html',
  styleUrls  : ['./stackspot-polling-chat.component.css'],
})
export class StackspotPollingChatComponent implements OnDestroy {
  /** URL base do API Gateway, ex: https://xxxx.execute-api.us-east-1.amazonaws.com */
  @Input() gatewayUrl = '';
  @Input() agentId    = '';
  @Input() darkMode   = false;

  messages       : Message[] = [{ role: 'agent', text: 'Olá! Como posso ajudar hoje?' }];
  input          = '';
  loading        = false;
  pollingStatus  = '';           // mensagem exibida enquanto poleia
  error          : string | null = null;
  conversationId : string | null = null;

  private pollTimer: ReturnType<typeof setTimeout> | null = null;

  @ViewChild('bottomRef')    bottomRef!   : ElementRef<HTMLDivElement>;
  @ViewChild('messageInput') messageInput!: ElementRef<HTMLTextAreaElement>;

  constructor(private readonly http: HttpClient) {}

  ngOnDestroy() { this.clearPollTimer(); }

  // ── Helpers ──────────────────────────────────────────────────────────────────

  private clearPollTimer() {
    if (this.pollTimer) { clearTimeout(this.pollTimer); this.pollTimer = null; }
  }

  scrollToBottom() {
    setTimeout(() => this.bottomRef?.nativeElement.scrollIntoView({ behavior: 'smooth' }), 50);
  }

  // ── API calls ─────────────────────────────────────────────────────────────────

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

  // ── Polling ───────────────────────────────────────────────────────────────────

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
        } catch (err: any) {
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

  // ── Send ──────────────────────────────────────────────────────────────────────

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
      // 1. Inicia o job — resposta imediata (< 1s)
      const { idConversa } = await this.startJob(userText);

      // 2. Polling até CONCLUIDO | FALHA | timeout
      const result = await this.pollUntilDone(idConversa);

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
