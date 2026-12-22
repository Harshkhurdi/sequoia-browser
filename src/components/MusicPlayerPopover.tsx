import React, { useEffect, useState } from 'react';
import {
  Disc3,
  Pause,
  Play,
  SkipBack,
  SkipForward,
  Volume2,
  VolumeX,
  X,
} from 'lucide-react';
import type { DesignConfig } from '../types/browser';
import {
  formatDuration,
  MUSIC_TRACKS,
  type MusicPlaybackState,
  type MusicTrack,
} from '../lib/musicPlayer';
import { CORNER_RADIUS_SPECS, PALETTE_SPECS } from '../lib/designSpec';

interface AlbumArtProps {
  track: MusicTrack;
  size: number;
  radiusPx: number;
}

const AlbumArt: React.FC<AlbumArtProps> = ({ track, size, radiusPx }) => {
  const [failed, setFailed] = useState(false);

  return (
    <div
      style={{
        width: size,
        height: size,
        borderRadius: `${radiusPx}px`,
        background: `linear-gradient(145deg, ${track.fallbackGradient[0]}, ${track.fallbackGradient[1]})`,
      }}
      className="relative shrink-0 overflow-hidden border border-black/[0.08] shadow-xs dark:border-white/[0.12]"
    >
      {track.coverUrl && !failed ? (
        <img
          src={track.coverUrl}
          alt={`${track.album} album artwork`}
          referrerPolicy="no-referrer"
          onError={() => setFailed(true)}
          className="h-full w-full object-cover"
        />
      ) : (
        <div className="flex h-full w-full items-center justify-center text-white/70">
          <Disc3 size={Math.round(size * 0.44)} strokeWidth={1.6} />
        </div>
      )}
    </div>
  );
};

interface SidebarMiniPlayerProps {
  music: MusicPlaybackState;
  config: DesignConfig;
  onTogglePlay: () => void;
  onOpenPlayer: () => void;
}

export const SidebarMiniPlayer: React.FC<SidebarMiniPlayerProps> = ({
  music,
  config,
  onTogglePlay,
  onOpenPlayer,
}) => {
  const track = MUSIC_TRACKS[music.trackIndex] ?? MUSIC_TRACKS[0];
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];
  const palette = PALETTE_SPECS[config.paletteId];
  const accentColor = config.theme === 'dark' ? palette.accentDark : palette.accentLight;
  const pct = track.durationSec > 0 ? Math.min(100, (music.currentTimeSec / track.durationSec) * 100) : 0;

  return (
    <div
      style={{ borderRadius: `${radius.innerPx + 1}px` }}
      className="mt-2 overflow-hidden border border-black/[0.07] bg-black/[0.03] transition-snappy hover:bg-black/[0.055] dark:border-white/[0.08] dark:bg-white/[0.04] dark:hover:bg-white/[0.065]"
    >
      <div className="flex items-center gap-2 px-2 py-1.5">
        <button
          type="button"
          onClick={onOpenPlayer}
          aria-label={`Open Music Player — ${track.title} by ${track.artist}`}
          className="flex min-w-0 flex-1 items-center gap-2 text-left"
        >
          <AlbumArt track={track} size={28} radiusPx={Math.max(radius.innerPx - 1, 4)} />
          <div className="min-w-0 flex-1">
            <p className="truncate text-[11.5px] font-medium leading-tight text-neutral-900 dark:text-neutral-100">
              {track.title}
            </p>
            <p className="truncate text-[10px] leading-tight text-neutral-500 dark:text-neutral-400">
              {track.artist}
            </p>
          </div>
        </button>

        <button
          type="button"
          onClick={onTogglePlay}
          aria-label={music.isPlaying ? 'Pause music' : 'Play music'}
          className="flex h-6 w-6 shrink-0 items-center justify-center rounded-full bg-black/[0.06] text-neutral-800 transition-snappy hover:bg-black/[0.12] dark:bg-white/[0.1] dark:text-neutral-100 dark:hover:bg-white/[0.18]"
        >
          {music.isPlaying ? (
            <Pause size={11} />
          ) : (
            <Play size={11} className="ml-0.5" />
          )}
        </button>
      </div>

      {/* Ultra-slim live progress hairline */}
      <div className="h-[2px] w-full bg-black/[0.05] dark:bg-white/[0.06]">
        <div
          style={{ width: `${pct}%`, backgroundColor: accentColor }}
          className="h-full transition-all duration-300"
        />
      </div>
    </div>
  );
};

interface MusicPlayerPopoverProps {
  open: boolean;
  music: MusicPlaybackState;
  config: DesignConfig;
  onClose: () => void;
  onTogglePlay: () => void;
  onNext: () => void;
  onPrev: () => void;
  onSeek: (seconds: number) => void;
  onVolumeChange: (volume: number) => void;
  onToggleMute: () => void;
  onSelectTrack: (index: number) => void;
}

export const MusicPlayerPopover: React.FC<MusicPlayerPopoverProps> = ({
  open,
  music,
  config,
  onClose,
  onTogglePlay,
  onNext,
  onPrev,
  onSeek,
  onVolumeChange,
  onToggleMute,
  onSelectTrack,
}) => {
  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        onClose();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, onClose]);

  if (!open) return null;

  const track = MUSIC_TRACKS[music.trackIndex] ?? MUSIC_TRACKS[0];
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];
  const palette = PALETTE_SPECS[config.paletteId];
  const accentColor = config.theme === 'dark' ? palette.accentDark : palette.accentLight;
  const accentSoft = config.theme === 'dark' ? palette.accentSoftDark : palette.accentSoftLight;
  const playButtonTextColor =
    config.paletteId === 'macos-blue'
      ? '#FFFFFF'
      : config.theme === 'dark'
        ? '#0B0B0F'
        : '#FFFFFF';
  const remaining = Math.max(0, track.durationSec - music.currentTimeSec);

  return (
    <div
      role="dialog"
      aria-modal="true"
      aria-label="Music Player"
      className="absolute inset-0 z-40 flex items-center justify-center bg-black/22 px-4 backdrop-blur-[2px] dark:bg-black/45"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        style={{ borderRadius: `${Math.max(radius.px + 4, 14)}px` }}
        className="w-full max-w-[380px] overflow-hidden border border-black/[0.12] bg-white/92 text-neutral-900 shadow-[0_24px_64px_rgba(0,0,0,0.26)] backdrop-blur-2xl dark:border-white/[0.13] dark:bg-[#17181F]/94 dark:text-neutral-100 dark:shadow-[0_28px_80px_rgba(0,0,0,0.68)]"
      >
        {/* Top Bar */}
        <div className="flex items-center justify-between border-b border-black/[0.06] px-4 py-3 dark:border-white/[0.07]">
          <div className="flex items-center gap-2">
            <span className="text-[12.5px] font-semibold tracking-[-0.01em]">Now Playing</span>
            {music.isPlaying && !music.isMuted && (
              <span className="flex h-2.5 items-end gap-[1.5px]" aria-hidden="true">
                <span
                  style={{ backgroundColor: accentColor }}
                  className="audio-bar-1 h-2.5 w-[2px] origin-bottom rounded-full"
                />
                <span
                  style={{ backgroundColor: accentColor }}
                  className="audio-bar-2 h-2.5 w-[2px] origin-bottom rounded-full"
                />
                <span
                  style={{ backgroundColor: accentColor }}
                  className="audio-bar-3 h-2.5 w-[2px] origin-bottom rounded-full"
                />
              </span>
            )}
          </div>
          <button
            type="button"
            onClick={onClose}
            aria-label="Close Music Player"
            className="flex h-6 w-6 items-center justify-center rounded-md text-neutral-400 transition-snappy hover:bg-black/[0.06] hover:text-neutral-800 dark:hover:bg-white/[0.1] dark:hover:text-white"
          >
            <X size={14} />
          </button>
        </div>

        {/* Hero Artwork & Track Metadata */}
        <div className="p-5">
          <div className="flex items-center gap-4">
            <AlbumArt track={track} size={84} radiusPx={radius.px} />
            <div className="min-w-0 flex-1">
              <h2 className="truncate font-sf-display text-[17px] font-semibold tracking-[-0.02em] text-neutral-950 dark:text-white">
                {track.title}
              </h2>
              <p className="mt-0.5 truncate text-[12.5px] text-neutral-500 dark:text-neutral-400">
                {track.artist} · {track.album}
              </p>
              <p className="mt-2 font-sf-mono text-[10.5px] text-neutral-400 dark:text-neutral-500">
                Ambient Focus · Lossless Synth
              </p>
            </div>
          </div>

          {/* Scrubber & Timestamps */}
          <div className="mt-5">
            <input
              type="range"
              min={0}
              max={track.durationSec}
              value={Math.floor(music.currentTimeSec)}
              onChange={(e) => onSeek(Number(e.target.value))}
              aria-label="Track progress"
              style={{ accentColor }}
              className="h-1 w-full cursor-pointer rounded-full"
            />
            <div className="mt-1.5 flex items-center justify-between font-sf-mono text-[10.5px] text-neutral-400 tabular-nums dark:text-neutral-500">
              <span>{formatDuration(music.currentTimeSec)}</span>
              <span>-{formatDuration(remaining)}</span>
            </div>
          </div>

          {/* Primary Transport Controls */}
          <div className="mt-4 flex items-center justify-between">
            <div className="flex items-center gap-1.5">
              <button
                type="button"
                onClick={onToggleMute}
                aria-label={music.isMuted ? 'Unmute music' : 'Mute music'}
                className="flex h-7 w-7 items-center justify-center rounded-md text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
              >
                {music.isMuted || music.volume === 0 ? (
                  <VolumeX size={14} />
                ) : (
                  <Volume2 size={14} />
                )}
              </button>
              <input
                type="range"
                min={0}
                max={100}
                value={music.isMuted ? 0 : Math.round(music.volume * 100)}
                onChange={(e) => onVolumeChange(Number(e.target.value) / 100)}
                aria-label="Music volume"
                style={{ accentColor }}
                className="h-1 w-[68px] cursor-pointer"
              />
            </div>

            <div className="flex items-center gap-2">
              <button
                type="button"
                onClick={onPrev}
                aria-label="Previous track"
                className="flex h-8 w-8 items-center justify-center rounded-full text-neutral-600 transition-snappy hover:bg-black/[0.06] hover:text-neutral-950 dark:text-neutral-300 dark:hover:bg-white/[0.1] dark:hover:text-white"
              >
                <SkipBack size={15} />
              </button>

              <button
                type="button"
                onClick={onTogglePlay}
                aria-label={music.isPlaying ? 'Pause track' : 'Play track'}
                style={{ backgroundColor: accentColor, color: playButtonTextColor }}
                className="flex h-10 w-10 items-center justify-center rounded-full shadow-sm transition-snappy hover:scale-[1.03] active:scale-[0.98]"
              >
                {music.isPlaying ? (
                  <Pause size={16} />
                ) : (
                  <Play size={16} className="ml-0.5" />
                )}
              </button>

              <button
                type="button"
                onClick={onNext}
                aria-label="Next track"
                className="flex h-8 w-8 items-center justify-center rounded-full text-neutral-600 transition-snappy hover:bg-black/[0.06] hover:text-neutral-950 dark:text-neutral-300 dark:hover:bg-white/[0.1] dark:hover:text-white"
              >
                <SkipForward size={15} />
              </button>
            </div>

            <span className="w-[40px] text-right font-sf-mono text-[10.5px] text-neutral-400">
              ⌘M
            </span>
          </div>

          {/* Curated Track Queue */}
          <div className="mt-5 border-t border-black/[0.06] pt-3 dark:border-white/[0.07]">
            <p className="mb-1.5 text-[11px] font-medium text-neutral-400 dark:text-neutral-500">
              Up Next
            </p>
            <div className="space-y-0.5">
              {MUSIC_TRACKS.map((item, idx) => {
                const isCurrent = idx === music.trackIndex;
                return (
                  <button
                    key={item.id}
                    type="button"
                    onClick={() => onSelectTrack(idx)}
                    style={{
                      borderRadius: `${radius.innerPx}px`,
                      backgroundColor: isCurrent ? accentSoft : undefined,
                    }}
                    className={`flex w-full items-center justify-between gap-3 px-2.5 py-1.5 text-left transition-snappy ${
                      isCurrent
                        ? 'text-neutral-950 dark:text-white'
                        : 'text-neutral-600 hover:bg-black/[0.04] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.05] dark:hover:text-neutral-200'
                    }`}
                  >
                    <div className="flex min-w-0 items-center gap-2.5">
                      <AlbumArt track={item} size={26} radiusPx={4} />
                      <div className="min-w-0">
                        <p className="truncate text-[12px] font-medium leading-tight">
                          {item.title}
                        </p>
                        <p className="truncate text-[10.5px] text-neutral-500 dark:text-neutral-400">
                          {item.artist}
                        </p>
                      </div>
                    </div>
                    <span className="shrink-0 font-sf-mono text-[10.5px] text-neutral-400 tabular-nums">
                      {formatDuration(item.durationSec)}
                    </span>
                  </button>
                );
              })}
            </div>
          </div>
        </div>
      </div>
    </div>
  );
};
