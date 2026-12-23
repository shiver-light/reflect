import {
  type ConnectionStats,
  type ICEServerConfig,
  filterStunOnlyIceServers,
  isRelayCandidate,
} from './protocol';

export interface PeerViewerCallbacks {
  onTrack: (stream: MediaStream) => void;
  onIceCandidate: (candidate: RTCIceCandidateInit) => void;
  onConnectionStateChange: (state: RTCPeerConnectionState) => void;
  onRelayDetected: () => void;
  onStats: (stats: ConnectionStats) => void;
}

export class PeerViewer {
  private pc: RTCPeerConnection | null = null;
  private statsTimer: number | null = null;
  private prevBytes = 0;
  private prevTs = 0;
  private pendingIce: RTCIceCandidateInit[] = [];
  private remoteSet = false;

  constructor(
    iceServers: ICEServerConfig[],
    private readonly callbacks: PeerViewerCallbacks
  ) {
    const stunOnly = filterStunOnlyIceServers(iceServers);
    this.pc = new RTCPeerConnection({
      iceServers: stunOnly,
      iceTransportPolicy: 'all',
    });

    // Viewer is strictly receive-only video; never requests camera/mic.
    this.pc.addTransceiver('video', { direction: 'recvonly' });

    this.pc.ontrack = (ev) => {
      const stream = ev.streams[0] ?? new MediaStream([ev.track]);
      this.callbacks.onTrack(stream);
    };

    this.pc.onicecandidate = (ev) => {
      if (!ev.candidate) return;
      if (isRelayCandidate(ev.candidate.candidate)) {
        return;
      }
      this.callbacks.onIceCandidate({
        candidate: ev.candidate.candidate,
        sdpMid: ev.candidate.sdpMid,
        sdpMLineIndex: ev.candidate.sdpMLineIndex,
      });
    };

    this.pc.onconnectionstatechange = () => {
      if (!this.pc) return;
      this.callbacks.onConnectionStateChange(this.pc.connectionState);
      if (this.pc.connectionState === 'connected') {
        this.startStatsLoop();
      }
    };
  }

  async handleOffer(sdp: string): Promise<string> {
    if (!this.pc) throw new Error('PeerConnection disposed');
    await this.pc.setRemoteDescription({ type: 'offer', sdp });
    this.remoteSet = true;

    for (const c of this.pendingIce) {
      await this.pc.addIceCandidate(c);
    }
    this.pendingIce = [];

    const answer = await this.pc.createAnswer();
    await this.pc.setLocalDescription(answer);
    return answer.sdp ?? '';
  }

  async addRemoteIce(cand: RTCIceCandidateInit): Promise<void> {
    if (!this.pc || !cand.candidate) return;
    if (isRelayCandidate(cand.candidate)) {
      this.callbacks.onRelayDetected();
      return;
    }
    if (!this.remoteSet) {
      this.pendingIce.push(cand);
      return;
    }
    await this.pc.addIceCandidate(cand);
  }

  dispose(): void {
    if (this.statsTimer !== null) {
      clearInterval(this.statsTimer);
      this.statsTimer = null;
    }
    if (this.pc) {
      this.pc.ontrack = null;
      this.pc.onicecandidate = null;
      this.pc.onconnectionstatechange = null;
      this.pc.close();
      this.pc = null;
    }
    this.pendingIce = [];
  }

  private startStatsLoop(): void {
    if (this.statsTimer !== null) return;
    this.statsTimer = window.setInterval(async () => {
      if (!this.pc) return;
      try {
        const report = await this.pc.getStats();
        let width = 0;
        let height = 0;
        let fps = 0;
        let bitrateKbps = 0;
        let rttMs = 0;
        let candidateType = 'unknown';

        const localCandidates = new Map<string, string>();
        let selectedPairId: string | null = null;

        report.forEach((stat) => {
          if (stat.type === 'local-candidate') {
            localCandidates.set(stat.id, stat.candidateType ?? 'unknown');
          }
          if (stat.type === 'transport' && stat.selectedCandidatePairId) {
            selectedPairId = stat.selectedCandidatePairId;
          }
          if (stat.type === 'inbound-rtp' && stat.kind === 'video') {
            width = stat.frameWidth ?? 0;
            height = stat.frameHeight ?? 0;
            fps = Math.round(stat.framesPerSecond ?? 0);
            const bytes = stat.bytesReceived ?? 0;
            const ts = stat.timestamp ?? 0;
            if (this.prevTs > 0 && ts > this.prevTs) {
              bitrateKbps = Math.round(((bytes - this.prevBytes) * 8) / (ts - this.prevTs));
            }
            this.prevBytes = bytes;
            this.prevTs = ts;
          }
        });

        report.forEach((stat) => {
          if (
            stat.type === 'candidate-pair' &&
            ((selectedPairId && stat.id === selectedPairId) || (stat.nominated && stat.state === 'succeeded'))
          ) {
            if (typeof stat.currentRoundTripTime === 'number') {
              rttMs = Math.round(stat.currentRoundTripTime * 1000);
            }
            const cType = localCandidates.get(stat.localCandidateId) ?? 'direct';
            candidateType = cType;
            if (cType === 'relay') {
              this.callbacks.onRelayDetected();
            }
          }
        });

        this.callbacks.onStats({
          state: this.pc.connectionState,
          width,
          height,
          fps,
          bitrateKbps,
          rttMs,
          candidateType,
        });
      } catch {
        // Ignore transient stats errors
      }
    }, 1000);
  }
}
