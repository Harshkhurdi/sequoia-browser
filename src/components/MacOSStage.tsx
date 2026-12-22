import React, { useEffect, useState } from 'react';
import { Folder, Moon, StickyNote, Sun, Terminal, Trash2 } from 'lucide-react';
import type { DesignConfig } from '../types/browser';
import { LOGO_CONCEPTS } from '../lib/designSpec';
import { BrandLogo } from './BrandLogo';

const WALLPAPER_DARK = '/src/assets/images/sequoia_wallpaper_dark_1797697653726.jpg';
const WALLPAPER_LIGHT = '/src/assets/images/sequoia_wallpaper_light_1797697653918.jpg';

interface MacOSStageProps {
  config: DesignConfig;
  windowMinimized: boolean;
  onToggleTheme: () => void;
  onRestoreOrToggleWindow: () => void;
  onNewTab: () => void;
  onOpenCommandBar: () => void;
  onOpenSettings: () => void;
  onOpenMusicPlayer: () => void;
  children: React.ReactNode;
}

export const MacOSStage: React.FC<MacOSStageProps> = ({
  config,
  windowMinimized,
  onToggleTheme,
  onRestoreOrToggleWindow,
  onNewTab,
  onOpenCommandBar,
  onOpenSettings,
  onOpenMusicPlayer,
  children,
}) => {
  const [darkImgFailed, setDarkImgFailed] = useState(false);
  const [lightImgFailed, setLightImgFailed] = useState(false);
  const [now, setNow] = useState(() => new Date());

  useEffect(() => {
    const timer = window.setInterval(() => setNow(new Date()), 30000);
    return () => window.clearInterval(timer);
  }, []);

  const activeLogo = LOGO_CONCEPTS.find((l) => l.id === config.logoId) ?? LOGO_CONCEPTS[0];
  const dateClock = now.toLocaleString([], {
    weekday: 'short',
    month: 'short',
    day: 'numeric',
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  });

  const isDark = config.theme === 'dark';

  return (
    <div className="relative flex h-screen w-screen flex-col overflow-hidden select-none">
      {/* Sequoia Abstract Wallpaper Layer with smooth theme transition & CSS fallback */}
      <div
        aria-hidden="true"
        className="pointer-events-none absolute inset-0 -z-10 bg-gradient-to-br from-[#0F121B] via-[#171B29] to-[#0B0D14] dark:from-[#0F121B] dark:via-[#171B29] dark:to-[#0B0D14]"
      >
        <div
          className={`absolute inset-0 bg-gradient-to-br from-[#F3F4F6] via-[#E5E8EE] to-[#D7DCE5] transition-opacity duration-300 ${
            isDark ? 'opacity-0' : 'opacity-100'
          }`}
        />

        {!darkImgFailed && (
          <img
            src={WALLPAPER_DARK}
            alt=""
            referrerPolicy="no-referrer"
            onError={() => setDarkImgFailed(true)}
            className={`absolute inset-0 h-full w-full object-cover transition-opacity duration-300 ${
              isDark ? 'opacity-100' : 'opacity-0'
            }`}
          />
        )}

        {!lightImgFailed && (
          <img
            src={WALLPAPER_LIGHT}
            alt=""
            referrerPolicy="no-referrer"
            onError={() => setLightImgFailed(true)}
            className={`absolute inset-0 h-full w-full object-cover transition-opacity duration-300 ${
              isDark ? 'opacity-0' : 'opacity-100'
            }`}
          />
        )}
      </div>

      {/* macOS Top Menu Bar */}
      <div className="z-20 flex h-[28px] w-full shrink-0 items-center justify-between border-b border-black/[0.06] bg-white/55 px-4 text-[12px] text-neutral-900 backdrop-blur-2xl dark:border-white/[0.07] dark:bg-black/35 dark:text-neutral-100">
        <div className="flex items-center gap-4">
          <div className="flex items-center gap-1.5 font-semibold tracking-[-0.01em]">
            <BrandLogo
              logoId={config.logoId}
              paletteId={config.paletteId}
              variant="mono"
              size={13}
            />
            <span className="whitespace-nowrap">{activeLogo.name}</span>
          </div>
          <nav aria-label="macOS menu bar" className="hidden items-center gap-3.5 text-neutral-700 dark:text-neutral-300 sm:flex">
            <button
              type="button"
              onClick={onNewTab}
              className="transition-snappy hover:text-neutral-950 dark:hover:text-white"
            >
              File
            </button>
            <button
              type="button"
              onClick={onOpenCommandBar}
              className="transition-snappy hover:text-neutral-950 dark:hover:text-white"
            >
              Go
            </button>
            <button
              type="button"
              onClick={onRestoreOrToggleWindow}
              className="transition-snappy hover:text-neutral-950 dark:hover:text-white"
            >
              Window
            </button>
            <button
              type="button"
              onClick={onOpenSettings}
              className="transition-snappy hover:text-neutral-950 dark:hover:text-white"
            >
              Settings
            </button>
            <button
              type="button"
              onClick={onOpenMusicPlayer}
              className="transition-snappy hover:text-neutral-950 dark:hover:text-white"
            >
              Music
            </button>
          </nav>
        </div>

        <div className="flex items-center gap-3">
          <button
            type="button"
            onClick={onToggleTheme}
            aria-label={isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode'}
            title={isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode'}
            className="flex items-center gap-1.5 rounded px-1.5 py-0.5 text-[11.5px] font-medium text-neutral-700 transition-snappy hover:bg-black/[0.07] dark:text-neutral-200 dark:hover:bg-white/[0.1]"
          >
            {isDark ? <Sun size={12} /> : <Moon size={12} />}
            <span className="hidden sm:inline">{isDark ? 'Dark' : 'Light'}</span>
          </button>
          <span className="font-medium text-neutral-800 tabular-nums dark:text-neutral-200">
            {dateClock}
          </span>
        </div>
      </div>

      {/* Main Centered Stage for the macOS Browser Window */}
      <main className="relative flex min-h-0 flex-1 items-center justify-center px-4 pb-[72px] pt-3 sm:px-7">
        {children}
      </main>

      {/* Authentic Frosted macOS Sequoia Dock */}
      <div className="pointer-events-none fixed inset-x-0 bottom-2.5 z-30 flex justify-center">
        <nav
          aria-label="macOS Dock"
          className="pointer-events-auto flex items-center gap-2 rounded-[18px] border border-black/[0.1] bg-white/55 px-2.5 py-1.5 shadow-[0_14px_40px_rgba(0,0,0,0.2)] backdrop-blur-2xl dark:border-white/[0.14] dark:bg-neutral-900/50 dark:shadow-[0_18px_48px_rgba(0,0,0,0.52)]"
        >
          {/* Minimalist Native Utility Icons */}
          <div
            aria-hidden="true"
            title="Finder"
            className="flex h-[40px] w-[40px] items-center justify-center rounded-[10px] bg-gradient-to-b from-sky-400 to-blue-600 text-white shadow-xs"
          >
            <Folder size={19} strokeWidth={1.8} />
          </div>

          <div
            aria-hidden="true"
            title="Terminal"
            className="flex h-[40px] w-[40px] items-center justify-center rounded-[10px] border border-white/15 bg-gradient-to-b from-neutral-800 to-neutral-950 text-neutral-100 shadow-xs"
          >
            <Terminal size={18} strokeWidth={1.9} />
          </div>

          <div
            aria-hidden="true"
            title="Notes"
            className="flex h-[40px] w-[40px] items-center justify-center rounded-[10px] bg-gradient-to-b from-amber-300 to-amber-500 text-neutral-950 shadow-xs"
          >
            <StickyNote size={18} strokeWidth={1.8} />
          </div>

          <div className="mx-0.5 h-7 w-px bg-black/15 dark:bg-white/15" />

          {/* Live Custom Browser App Icon */}
          <button
            type="button"
            onClick={onRestoreOrToggleWindow}
            aria-label={`${activeLogo.name} Browser (${windowMinimized ? 'Restore window' : 'Running'})`}
            title={`${activeLogo.name} Browser`}
            className="group relative flex flex-col items-center transition-snappy hover:-translate-y-1"
          >
            <BrandLogo
              logoId={config.logoId}
              paletteId={config.paletteId}
              theme={config.theme}
              variant="squircle"
              size={42}
              className="drop-shadow-[0_4px_10px_rgba(0,0,0,0.28)]"
            />
            <span
              className={`mt-0.5 h-1 w-1 rounded-full transition-snappy ${
                windowMinimized
                  ? 'bg-neutral-400/70'
                  : 'bg-neutral-900 dark:bg-white'
              }`}
            />
          </button>

          <div className="mx-0.5 h-7 w-px bg-black/15 dark:bg-white/15" />

          <div
            aria-hidden="true"
            title="Trash"
            className="flex h-[40px] w-[40px] items-center justify-center rounded-[10px] border border-black/10 bg-white/70 text-neutral-500 shadow-xs dark:border-white/10 dark:bg-white/[0.08] dark:text-neutral-300"
          >
            <Trash2 size={17} strokeWidth={1.7} />
          </div>
        </nav>
      </div>
    </div>
  );
};
