import type { MusicTrack } from './musicPlayer';

/**
 * Calm, minimalist Web Audio ambient synth engine so pressing Play in the
 * browser's Music Player produces real, warm focus audio with zero external
 * audio URL dependencies.
 */
class AmbientAudioEngine {
  private ctx: AudioContext | null = null;
  private masterGain: GainNode | null = null;
  private filterNode: BiquadFilterNode | null = null;
  private oscillators: OscillatorNode[] = [];
  private activeTrackId: string | null = null;

  private ensureContext(): AudioContext | null {
    if (typeof window === 'undefined') return null;
    const AudioCtx =
      window.AudioContext ||
      (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
    if (!AudioCtx) return null;

    if (!this.ctx) {
      this.ctx = new AudioCtx();
      this.filterNode = this.ctx.createBiquadFilter();
      this.filterNode.type = 'lowpass';
      this.filterNode.frequency.value = 620;
      this.filterNode.Q.value = 0.7;

      this.masterGain = this.ctx.createGain();
      this.masterGain.gain.value = 0.0001;

      this.filterNode.connect(this.masterGain);
      this.masterGain.connect(this.ctx.destination);
    }
    return this.ctx;
  }

  private stopOscillators() {
    for (const osc of this.oscillators) {
      try {
        osc.stop();
        osc.disconnect();
      } catch {
        // Ignore already stopped oscillators
      }
    }
    this.oscillators = [];
    this.activeTrackId = null;
  }

  public sync(track: MusicTrack, isPlaying: boolean, volume: number, isMuted: boolean) {
    if (!isPlaying) {
      if (this.ctx && this.masterGain) {
        const now = this.ctx.currentTime;
        this.masterGain.gain.cancelScheduledValues(now);
        this.masterGain.gain.setTargetAtTime(0.0001, now, 0.14);
      }
      return;
    }

    const ctx = this.ensureContext();
    if (!ctx || !this.masterGain || !this.filterNode) return;

    if (ctx.state === 'suspended') {
      ctx.resume().catch(() => {});
    }

    if (this.activeTrackId !== track.id || this.oscillators.length === 0) {
      this.stopOscillators();
      this.activeTrackId = track.id;

      track.chordHz.forEach((freq, idx) => {
        const osc = ctx.createOscillator();
        const voiceGain = ctx.createGain();

        osc.type = idx === 0 ? 'sine' : 'triangle';
        osc.frequency.value = freq;
        // Subtle organic detune for warm analog glass pad feel
        osc.detune.value = (idx - 1.5) * 3.5;

        voiceGain.gain.value = idx === 0 ? 0.28 : 0.14;
        osc.connect(voiceGain);
        voiceGain.connect(this.filterNode!);
        osc.start();
        this.oscillators.push(osc);
      });
    }

    const targetGain = isMuted ? 0.0001 : Math.max(0.0001, volume * 0.12);
    const now = ctx.currentTime;
    this.masterGain.gain.cancelScheduledValues(now);
    this.masterGain.gain.setTargetAtTime(targetGain, now, 0.16);
  }

  public dispose() {
    this.stopOscillators();
    if (this.ctx) {
      this.ctx.close().catch(() => {});
      this.ctx = null;
      this.masterGain = null;
      this.filterNode = null;
    }
  }
}

export const ambientAudioEngine = new AmbientAudioEngine();
