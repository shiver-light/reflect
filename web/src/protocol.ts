export type SessionState =
  | 'IDLE'
  | 'JOINING'
  | 'WAITING_CONFIRMATION'
  | 'CONNECTING_P2P'
  | 'CONNECTED'
  | 'RECONNECTING'
  | 'ENDED'
  | 'FAILED';

export interface ICEServerConfig {
  urls: string[];
}

export interface Envelope<T = unknown> {
  type: string;
  sessionId?: string;
  requestId?: string;
  payload?: T;
}

export interface ConnectionStats {
  state: string;
  width: number;
  height: number;
  fps: number;
  bitrateKbps: number;
  rttMs: number;
  candidateType: string;
}

export function isRelayCandidate(candidate: string): boolean {
  const lower = candidate.toLowerCase();
  return lower.includes(' typ relay') || lower.startsWith('typ relay');
}

export function filterStunOnlyIceServers(servers: ICEServerConfig[]): RTCIceServer[] {
  return servers
    .map((s) => ({
      urls: s.urls.filter((u) => u.trim().toLowerCase().startsWith('stun:')),
    }))
    .filter((s) => s.urls.length > 0);
}

export function validateStunUrl(url: string): boolean {
  return url.trim().toLowerCase().startsWith('stun:');
}
