import type { Envelope } from './protocol';

export type SignalingListener = (env: Envelope) => void;

export class SignalingClient {
  private ws: WebSocket | null = null;
  private heartbeatTimer: number | null = null;
  private closedByUser = false;

  constructor(
    private readonly url: string,
    private readonly onMessage: SignalingListener,
    private readonly onOpen: () => void,
    private readonly onClose: (clean: boolean) => void
  ) {}

  connect(): void {
    this.closedByUser = false;
    this.ws = new WebSocket(this.url);

    this.ws.onopen = () => {
      this.startHeartbeat();
      this.onOpen();
    };

    this.ws.onmessage = (event) => {
      try {
        const env = JSON.parse(String(event.data)) as Envelope;
        this.onMessage(env);
      } catch {
        // Ignore malformed payloads
      }
    };

    this.ws.onclose = () => {
      this.stopHeartbeat();
      this.onClose(this.closedByUser);
    };

    this.ws.onerror = () => {
      // onclose handles cleanup/reconnect
    };
  }

  send(type: string, payload: unknown = {}, sessionId?: string): void {
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) return;
    const env: Envelope = { type, payload };
    if (sessionId) env.sessionId = sessionId;
    this.ws.send(JSON.stringify(env));
  }

  close(): void {
    this.closedByUser = true;
    this.stopHeartbeat();
    if (this.ws) {
      this.ws.onclose = null;
      this.ws.close();
      this.ws = null;
    }
  }

  private startHeartbeat(): void {
    this.stopHeartbeat();
    this.heartbeatTimer = window.setInterval(() => {
      this.send('ping', {});
    }, 15000);
  }

  private stopHeartbeat(): void {
    if (this.heartbeatTimer !== null) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = null;
    }
  }
}
