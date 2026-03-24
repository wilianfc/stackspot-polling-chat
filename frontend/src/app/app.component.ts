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
      flex        : 1;
      padding     : 5px 10px;
      font-size   : 13px;
      border      : 1px solid #e5e7eb;
      border-radius: 8px;
      outline     : none;
      font-family : monospace;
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
      flex        : 1;
      padding     : 5px 10px;
      font-size   : 13px;
      border      : 1px solid #e5e7eb;
      border-radius: 8px;
      outline     : none;
      font-family : monospace;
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
