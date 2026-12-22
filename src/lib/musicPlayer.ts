export interface MusicTrack {
  id: string;
  title: string;
  artist: string;
  album: string;
  durationSec: number;
  coverUrl?: string;
  fallbackGradient: [string, string];
  chordHz: number[];
  pulseBpm: number;
}

export interface MusicPlaybackState {
  trackIndex: number;
  isPlaying: boolean;
  currentTimeSec: number;
  volume: number;
  isMuted: boolean;
}

export const MUSIC_TRACKS: MusicTrack[] = [
  {
    id: 'glass-horizon',
    title: 'Glass Horizon',
    artist: 'Kōji Sato',
    album: 'Sequoia Sessions',
    durationSec: 222,
    coverUrl: '/src/assets/images/album_glass_horizon_1797698715891.jpg',
    fallbackGradient: ['#1B2030', '#0D1018'],
    chordHz: [146.83, 220.0, 277.18, 329.63], // Dmaj9
    pulseBpm: 68,
  },
  {
    id: 'alabaster-light',
    title: 'Alabaster Light',
    artist: 'Nori Takahashi',
    album: 'Quiet Hours',
    durationSec: 244,
    coverUrl: '/src/assets/images/album_alabaster_light_1797698716553.jpg',
    fallbackGradient: ['#D9D5CE', '#ACA69E'],
    chordHz: [196.0, 246.94, 293.66, 369.99], // Gmaj7
    pulseBpm: 62,
  },
  {
    id: 'optical-drift',
    title: 'Optical Drift',
    artist: 'Studio Aether',
    album: 'Tactile Tape',
    durationSec: 195,
    coverUrl: '/src/assets/images/design_film_frame_1797697655695.jpg',
    fallbackGradient: ['#19252B', '#0B1014'],
    chordHz: [130.81, 196.0, 246.94, 293.66], // Cmaj9
    pulseBpm: 74,
  },
  {
    id: 'midnight-silk',
    title: 'Midnight Silk',
    artist: 'Astrid Lindqvist',
    album: 'Nordic Focus',
    durationSec: 258,
    coverUrl: '/src/assets/images/sequoia_wallpaper_dark_1797697653726.jpg',
    fallbackGradient: ['#1D1E2E', '#0E0F17'],
    chordHz: [174.61, 207.65, 261.63, 311.13], // Fm7
    pulseBpm: 64,
  },
];

export const INITIAL_MUSIC_STATE: MusicPlaybackState = {
  trackIndex: 0,
  isPlaying: false,
  currentTimeSec: 46,
  volume: 0.72,
  isMuted: false,
};

export function formatDuration(seconds: number): string {
  const safe = Math.max(0, Math.floor(seconds));
  const mins = Math.floor(safe / 60);
  const secs = safe % 60;
  return `${mins}:${String(secs).padStart(2, '0')}`;
}

export function getNextTrackIndex(currentIndex: number, total: number): number {
  if (total <= 0) return 0;
  return (currentIndex + 1) % total;
}

export function getPrevTrackIndex(currentIndex: number, total: number): number {
  if (total <= 0) return 0;
  return (currentIndex - 1 + total) % total;
}

export function clampProgress(seconds: number, durationSec: number): number {
  if (durationSec <= 0) return 0;
  return Math.max(0, Math.min(seconds, durationSec));
}

export function advancePlayback(
  state: MusicPlaybackState,
  tracks: MusicTrack[],
  deltaSec = 1
): MusicPlaybackState {
  if (!state.isPlaying || tracks.length === 0) return state;
  const current = tracks[state.trackIndex] ?? tracks[0];
  const nextTime = state.currentTimeSec + deltaSec;
  if (nextTime >= current.durationSec) {
    return {
      ...state,
      trackIndex: getNextTrackIndex(state.trackIndex, tracks.length),
      currentTimeSec: 0,
    };
  }
  return {
    ...state,
    currentTimeSec: nextTime,
  };
}
