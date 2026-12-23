import './styles.css';
import {
  type ConnectionStats,
  type ICEServerConfig,
  type SessionState,
  validateStunUrl,
} from './protocol';
import { SignalingClient } from './signaling';
import { PeerViewer } from './webrtc';

const DEFAULT_WS_HOST = location.port === '5173' ? `${location.hostname}:8080` : location.host;
const DEFAULT_WS_URL = `${location.protocol === 'https:' ? 'wss' : 'ws'}://${DEFAULT_WS_HOST}/ws`;
const DEFAULT_STUN_URL = 'stun:stun.l.google.com:19302';

type ViewMode = 'home' | 'join' | 'connecting' | 'viewer' | 'settings';

interface AppState {
  view: ViewMode;
  sessionState: SessionState;
  wsUrl: string;
  stunUrl: string;
  code: string;
  token: string;
  sessionId: string;
  peerSecret: string;
  hostLabel: string;
  errorMsg: string;
  showStats: boolean;
  stats: ConnectionStats;
  reconnectAttempts: number;
}

const state: AppState = {
  view: 'home',
  sessionState: 'IDLE',
  wsUrl: localStorage.getItem('reflect_ws_url') || DEFAULT_WS_URL,
  stunUrl: localStorage.getItem('reflect_stun_url') || DEFAULT_STUN_URL,
  code: '',
  token: new URLSearchParams(location.search).get('token') || '',
  sessionId: '',
  peerSecret: '',
  hostLabel: '',
  errorMsg: '',
  showStats: false,
  reconnectAttempts: 0,
  stats: {
    state: 'new',
    width: 0,
    height: 0,
    fps: 0,
    bitrateKbps: 0,
    rttMs: 0,
    candidateType: '-',
  },
};

let signaling: SignalingClient | null = null;
let peerViewer: PeerViewer | null = null;
let remoteStream: MediaStream | null = null;
let connectTimeout: number | null = null;

function cleanupSession(nextView: ViewMode = 'home', nextState: SessionState = 'IDLE'): void {
  if (connectTimeout !== null) {
    clearTimeout(connectTimeout);
    connectTimeout = null;
  }
  if (peerViewer) {
    peerViewer.dispose();
    peerViewer = null;
  }
  if (signaling) {
    signaling.close();
    signaling = null;
  }
  remoteStream = null;
  state.sessionId = '';
  state.peerSecret = '';
  state.reconnectAttempts = 0;
  state.sessionState = nextState;
  state.view = nextView;
  render();
}

function startJoin(code: string, token: string): void {
  state.errorMsg = '';
  state.code = code.trim();
  state.token = token.trim();
  state.sessionState = 'JOINING';
  state.view = 'connecting';
  render();

  signaling = new SignalingClient(
    state.wsUrl,
    (env) => handleSignalMessage(env),
    () => {
      if (state.sessionState === 'RECONNECTING' && state.sessionId && state.peerSecret) {
        signaling?.send('rejoin_session', {
          sessionId: state.sessionId,
          role: 'viewer',
          peerSecret: state.peerSecret,
        });
      } else {
        signaling?.send('join_session', {
          code: state.code || undefined,
          token: state.token || undefined,
          viewerLabel: `Web (${navigator.platform || 'Browser'})`,
        });
      }
    },
    (clean) => {
      if (clean || state.sessionState === 'ENDED' || state.sessionState === 'FAILED') return;
      if (state.sessionId && state.peerSecret && state.reconnectAttempts < 3) {
        state.reconnectAttempts++;
        state.sessionState = 'RECONNECTING';
        render();
        window.setTimeout(() => signaling?.connect(), 2000);
      } else {
        state.errorMsg = 'Signaling connection lost.';
        cleanupSession('connecting', 'FAILED');
      }
    }
  );
  signaling.connect();
}

function handleSignalMessage(env: { type: string; sessionId?: string; payload?: unknown }): void {
  const payload = (env.payload ?? {}) as Record<string, unknown>;

  switch (env.type) {
    case 'join_pending':
      state.sessionId = String(payload.sessionId ?? env.sessionId ?? '');
      state.hostLabel = String(payload.hostLabel ?? 'Host');
      state.peerSecret = String(payload.peerSecret ?? '');
      state.sessionState = 'WAITING_CONFIRMATION';
      render();
      break;

    case 'join_rejected':
      state.errorMsg = `Host declined or timed out (${String(payload.reason ?? 'rejected')}).`;
      cleanupSession('connecting', 'FAILED');
      break;

    case 'session_ready': {
      state.sessionId = String(payload.sessionId ?? env.sessionId ?? state.sessionId);
      state.sessionState = 'CONNECTING_P2P';
      const servers = (payload.iceServers as ICEServerConfig[] | undefined) ?? [
        { urls: [state.stunUrl] },
      ];
      initPeerViewer(servers);
      render();
      break;
    }

    case 'signal_offer':
      if (peerViewer && typeof payload.sdp === 'string') {
        peerViewer
          .handleOffer(payload.sdp)
          .then((answerSdp) => {
            signaling?.send('signal_answer', { sdp: answerSdp }, state.sessionId);
          })
          .catch(() => {
            state.errorMsg = 'Failed to negotiate WebRTC offer.';
            cleanupSession('connecting', 'FAILED');
          });
      }
      break;

    case 'signal_ice':
      if (peerViewer && typeof payload.candidate === 'string') {
        void peerViewer.addRemoteIce({
          candidate: payload.candidate,
          sdpMid: (payload.sdpMid as string | null) ?? null,
          sdpMLineIndex: (payload.sdpMLineIndex as number | null) ?? null,
        });
      }
      break;

    case 'peer_disconnected':
      state.sessionState = 'RECONNECTING';
      render();
      break;

    case 'peer_reconnected':
      state.sessionState = 'CONNECTED';
      render();
      break;

    case 'session_ended':
      cleanupSession('home', 'ENDED');
      break;

    case 'error':
      state.errorMsg = `${String(payload.code ?? 'ERROR')}: ${String(payload.message ?? 'Unknown error')}`;
      cleanupSession('connecting', 'FAILED');
      break;
  }
}

function initPeerViewer(iceServers: ICEServerConfig[]): void {
  peerViewer?.dispose();
  if (connectTimeout !== null) clearTimeout(connectTimeout);

  connectTimeout = window.setTimeout(() => {
    if (state.sessionState === 'CONNECTING_P2P') {
      state.errorMsg = 'P2P direct connection timed out (no relay fallback allowed).';
      signaling?.send('end_session', { reason: 'p2p_timeout' }, state.sessionId);
      cleanupSession('connecting', 'FAILED');
    }
  }, 20000);

  peerViewer = new PeerViewer(iceServers, {
    onTrack: (stream) => {
      remoteStream = stream;
      state.view = 'viewer';
      render();
      const video = document.getElementById('remote-video') as HTMLVideoElement | null;
      if (video) {
        video.srcObject = remoteStream;
      }
    },
    onIceCandidate: (cand) => {
      signaling?.send('signal_ice', cand, state.sessionId);
    },
    onConnectionStateChange: (pcState) => {
      state.stats.state = pcState;
      if (pcState === 'connected') {
        if (connectTimeout !== null) {
          clearTimeout(connectTimeout);
          connectTimeout = null;
        }
        state.sessionState = 'CONNECTED';
        state.view = 'viewer';
        render();
      } else if (pcState === 'failed') {
        state.errorMsg = 'P2P direct connection failed. Relay is disabled.';
        signaling?.send('end_session', { reason: 'p2p_failed' }, state.sessionId);
        cleanupSession('connecting', 'FAILED');
      } else if (pcState === 'disconnected') {
        state.sessionState = 'RECONNECTING';
        render();
      }
    },
    onRelayDetected: () => {
      state.errorMsg = 'Relay ICE candidate rejected by P2P-only policy.';
      signaling?.send('end_session', { reason: 'relay_forbidden' }, state.sessionId);
      cleanupSession('connecting', 'FAILED');
    },
    onStats: (stats) => {
      state.stats = stats;
      const statsEl = document.getElementById('stats-readout');
      if (statsEl) {
        statsEl.textContent = `${stats.width}x${stats.height} · ${stats.fps}fps · ${stats.bitrateKbps}kbps · ${stats.rttMs}ms · ${stats.candidateType}`;
      }
    },
  });
}

function render(): void {
  const root = document.getElementById('app');
  if (!root) return;

  if (state.view === 'viewer') {
    root.innerHTML = `
      <div class="shell">
        <div class="viewer-stage" id="viewer-stage">
          <video id="remote-video" class="viewer-video" autoplay playsinline muted></video>
          <div class="viewer-hud">
            <div class="hud-pill">
              <span class="dot ${state.sessionState === 'RECONNECTING' ? 'warn' : ''}"></span>
              <span>${state.sessionState === 'RECONNECTING' ? 'Reconnecting...' : 'P2P Live'}</span>
              ${state.showStats ? `<span id="stats-readout">${state.stats.width}x${state.stats.height} · ${state.stats.fps}fps · ${state.stats.bitrateKbps}kbps · ${state.stats.rttMs}ms</span>` : ''}
            </div>
            <div class="hud-pill">
              <button class="btn" id="btn-stats">${state.showStats ? 'Hide Stats' : 'Stats'}</button>
              <button class="btn" id="btn-fullscreen">Fullscreen</button>
              <button class="btn btn-danger" id="btn-disconnect">Disconnect</button>
            </div>
          </div>
        </div>
      </div>
    `;

    const video = document.getElementById('remote-video') as HTMLVideoElement | null;
    if (video && remoteStream && video.srcObject !== remoteStream) {
      video.srcObject = remoteStream;
    }

    document.getElementById('btn-stats')?.addEventListener('click', () => {
      state.showStats = !state.showStats;
      render();
    });
    document.getElementById('btn-fullscreen')?.addEventListener('click', () => {
      const stage = document.getElementById('viewer-stage');
      if (!document.fullscreenElement) {
        void stage?.requestFullscreen();
      } else {
        void document.exitFullscreen();
      }
    });
    document.getElementById('btn-disconnect')?.addEventListener('click', () => {
      signaling?.send('end_session', { reason: 'user_ended' }, state.sessionId);
      cleanupSession('home', 'ENDED');
    });
    return;
  }

  let bodyHtml = '';
  if (state.view === 'home') {
    bodyHtml = `
      <div class="panel">
        <div class="title">Watch Screen</div>
        <div class="subtitle">Web supports 1-to-1 P2P viewing only. No camera or microphone access is requested.</div>
        <button class="btn btn-primary" id="btn-go-join">Enter Connection Code</button>
      </div>
    `;
  } else if (state.view === 'join') {
    bodyHtml = `
      <div class="panel">
        <div class="title">Enter Code</div>
        <div class="subtitle">Enter the 6-digit code shown on the iOS or Android device.</div>
        <input id="input-code" class="input code-input" maxlength="6" inputmode="numeric" placeholder="000000" value="${state.code}" />
        ${state.errorMsg ? `<div class="error-text">${state.errorMsg}</div>` : ''}
        <div class="btn-row">
          <button class="btn" id="btn-back-home">Back</button>
          <button class="btn btn-primary" id="btn-connect">Connect</button>
        </div>
      </div>
    `;
  } else if (state.view === 'connecting') {
    const statusText =
      state.sessionState === 'FAILED'
        ? 'Direct P2P Connection Failed'
        : state.sessionState === 'WAITING_CONFIRMATION'
          ? `Waiting for ${state.hostLabel || 'Host'} to accept...`
          : state.sessionState === 'CONNECTING_P2P'
            ? 'Establishing P2P connection (STUN-only)...'
            : 'Connecting to signaling server...';

    bodyHtml = `
      <div class="panel">
        <div class="title">${statusText}</div>
        ${state.errorMsg ? `<div class="error-text">${state.errorMsg}</div>` : '<div class="subtitle">Video streams directly between peers via DTLS-SRTP.</div>'}
        <button class="btn" id="btn-cancel-connect">${state.sessionState === 'FAILED' ? 'Back' : 'Cancel'}</button>
      </div>
    `;
  } else if (state.view === 'settings') {
    bodyHtml = `
      <div class="panel">
        <div class="title">Settings</div>
        <label class="subtitle">Signaling WebSocket URL</label>
        <input id="input-ws" class="input" value="${state.wsUrl}" />
        <label class="subtitle">STUN Server URL (STUN-only)</label>
        <input id="input-stun" class="input" value="${state.stunUrl}" />
        ${state.errorMsg ? `<div class="error-text">${state.errorMsg}</div>` : ''}
        <div class="btn-row">
          <button class="btn" id="btn-back-home">Back</button>
          <button class="btn btn-primary" id="btn-save-settings">Save</button>
        </div>
      </div>
    `;
  }

  root.innerHTML = `
    <div class="shell">
      <header class="topbar">
        <div class="brand">Reflect<span>映</span></div>
        <button class="btn" id="btn-settings">${state.view === 'settings' ? 'Close' : 'Settings'}</button>
      </header>
      <main class="center-stage">${bodyHtml}</main>
    </div>
  `;

  document.getElementById('btn-settings')?.addEventListener('click', () => {
    state.errorMsg = '';
    state.view = state.view === 'settings' ? 'home' : 'settings';
    render();
  });
  document.getElementById('btn-go-join')?.addEventListener('click', () => {
    state.errorMsg = '';
    state.view = 'join';
    render();
  });
  document.getElementById('btn-back-home')?.addEventListener('click', () => {
    state.errorMsg = '';
    state.view = 'home';
    render();
  });
  document.getElementById('btn-connect')?.addEventListener('click', () => {
    const codeEl = document.getElementById('input-code') as HTMLInputElement | null;
    const code = codeEl?.value.replace(/\D/g, '') ?? '';
    if (code.length !== 6) {
      state.errorMsg = 'Please enter a valid 6-digit code.';
      render();
      return;
    }
    startJoin(code, '');
  });
  document.getElementById('btn-cancel-connect')?.addEventListener('click', () => {
    if (state.sessionId) {
      signaling?.send('end_session', { reason: 'user_cancelled' }, state.sessionId);
    }
    state.errorMsg = '';
    cleanupSession('home', 'IDLE');
  });
  document.getElementById('btn-save-settings')?.addEventListener('click', () => {
    const ws = (document.getElementById('input-ws') as HTMLInputElement).value.trim();
    const stun = (document.getElementById('input-stun') as HTMLInputElement).value.trim();
    if (!validateStunUrl(stun)) {
      state.errorMsg = 'Only stun: URLs are permitted (TURN is forbidden).';
      render();
      return;
    }
    state.wsUrl = ws;
    state.stunUrl = stun;
    localStorage.setItem('reflect_ws_url', ws);
    localStorage.setItem('reflect_stun_url', stun);
    state.errorMsg = '';
    state.view = 'home';
    render();
  });
}

document.title = navigator.language.toLowerCase().startsWith('zh') ? '映' : 'Reflect';

if (state.token) {
  startJoin('', state.token);
} else {
  render();
}
