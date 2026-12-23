import { describe, expect, it } from 'vitest';
import { filterStunOnlyIceServers, isRelayCandidate, validateStunUrl } from './protocol';

describe('P2P & STUN-only policy checks', () => {
  it('detects relay ICE candidates', () => {
    expect(isRelayCandidate('candidate:1 1 UDP 123 1.2.3.4 3478 typ relay raddr 0.0.0.0')).toBe(true);
    expect(isRelayCandidate('candidate:1 1 UDP 123 192.168.1.2 54321 typ host')).toBe(false);
    expect(isRelayCandidate('candidate:2 1 UDP 123 203.0.113.5 54321 typ srflx')).toBe(false);
  });

  it('filters out non-STUN ICE servers', () => {
    const filtered = filterStunOnlyIceServers([
      { urls: ['stun:stun.l.google.com:19302', 'turn:turn.example.com:3478'] },
      { urls: ['turns:turn.example.com:5349'] },
    ]);
    expect(filtered).toEqual([{ urls: ['stun:stun.l.google.com:19302'] }]);
  });

  it('validates STUN URLs', () => {
    expect(validateStunUrl('stun:stun.example.com:3478')).toBe(true);
    expect(validateStunUrl('turn:turn.example.com:3478')).toBe(false);
  });
});
