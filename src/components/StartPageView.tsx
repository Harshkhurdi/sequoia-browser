import React, { useEffect, useState } from 'react';
import { ArrowRight, Search } from 'lucide-react';
import type { DesignConfig, FavoriteTile } from '../types/browser';
import { CORNER_RADIUS_SPECS, LOGO_CONCEPTS, PALETTE_SPECS } from '../lib/designSpec';
import { BrandLogo, TabFavicon } from './BrandLogo';

interface StartPageViewProps {
  config: DesignConfig;
  favorites: FavoriteTile[];
  onNavigate: (input: string) => void;
  onOpenCommandBar: () => void;
}

export const StartPageView: React.FC<StartPageViewProps> = ({
  config,
  favorites,
  onNavigate,
  onOpenCommandBar,
}) => {
  const [inputValue, setInputValue] = useState('');
  const [now, setNow] = useState(() => new Date());

  useEffect(() => {
    const timer = window.setInterval(() => setNow(new Date()), 30000);
    return () => window.clearInterval(timer);
  }, []);

  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];
  const palette = PALETTE_SPECS[config.paletteId];
  const activeLogo = LOGO_CONCEPTS.find((l) => l.id === config.logoId) ?? LOGO_CONCEPTS[0];
  const accentColor = config.theme === 'dark' ? palette.accentDark : palette.accentLight;

  const formattedTime = now.toLocaleTimeString([], {
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  });

  const hours = now.getHours();
  const greeting =
    hours < 12 ? 'Good morning' : hours < 18 ? 'Good afternoon' : 'Good evening';

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    if (!inputValue.trim()) return;
    onNavigate(inputValue);
    setInputValue('');
  };

  return (
    <div className="relative flex h-full w-full flex-col items-center justify-center overflow-y-auto px-6 py-10 macos-scroll">
      <div className="flex w-full max-w-[600px] flex-col items-center">
        {/* Subtle Brand Mark & Optional Minimal Clock */}
        <div className="mb-8 flex flex-col items-center gap-3 text-center">
          <div className="flex items-center justify-center">
            <BrandLogo
              logoId={config.logoId}
              paletteId={config.paletteId}
              theme={config.theme}
              variant="squircle"
              size={52}
              className="drop-shadow-[0_10px_24px_rgba(0,0,0,0.22)] transition-snappy"
            />
          </div>

          {config.showStartClock ? (
            <div className="flex flex-col items-center">
              <time className="font-sf-display text-[36px] font-light leading-none tracking-[-0.03em] text-neutral-900 dark:text-neutral-100 tabular-nums">
                {formattedTime}
              </time>
              <p className="mt-1.5 text-[12px] font-medium tracking-[-0.005em] text-neutral-500 dark:text-neutral-400">
                {greeting} · {activeLogo.name}
              </p>
            </div>
          ) : (
            <p className="text-[13px] font-medium tracking-[-0.01em] text-neutral-500 dark:text-neutral-400">
              {activeLogo.name}
            </p>
          )}
        </div>

        {/* Centered Instant-Focus Glass URL / Search Input */}
        <form onSubmit={handleSubmit} className="w-full">
          <div
            style={{ borderRadius: `${Math.max(radius.px + 2, 10)}px` }}
            className="group relative flex items-center border border-black/[0.08] bg-white/75 px-4 py-3 shadow-[0_6px_28px_rgba(0,0,0,0.06)] backdrop-blur-xl transition-snappy focus-within:border-black/20 focus-within:bg-white/95 dark:border-white/[0.1] dark:bg-white/[0.055] dark:shadow-[0_10px_36px_rgba(0,0,0,0.34)] dark:focus-within:border-white/22 dark:focus-within:bg-white/[0.09]"
          >
            <Search
              size={16}
              strokeWidth={1.8}
              className="mr-3 shrink-0 text-neutral-400 transition-snappy group-focus-within:text-neutral-700 dark:text-neutral-500 dark:group-focus-within:text-neutral-200"
            />
            <input
              type="text"
              value={inputValue}
              onChange={(e) => setInputValue(e.target.value)}
              placeholder="Search or enter website name"
              aria-label="Start page search or URL input"
              className="w-full bg-transparent text-[14px] text-neutral-900 placeholder:text-neutral-400 focus:outline-none dark:text-neutral-100 dark:placeholder:text-neutral-500"
            />
            {inputValue.trim() ? (
              <button
                type="submit"
                aria-label="Go to URL or search"
                style={{ backgroundColor: accentColor, borderRadius: `${radius.innerPx}px` }}
                className="ml-2 flex h-7 w-7 shrink-0 items-center justify-center text-white dark:text-neutral-950 transition-snappy hover:opacity-90"
              >
                <ArrowRight size={14} strokeWidth={2.2} />
              </button>
            ) : (
              <button
                type="button"
                onClick={onOpenCommandBar}
                aria-label="Open Command Bar"
                style={{ borderRadius: `${radius.innerPx}px` }}
                className="ml-2 shrink-0 border border-black/[0.08] bg-black/[0.035] px-2 py-0.5 font-sf-mono text-[11px] text-neutral-500 transition-snappy hover:bg-black/[0.07] hover:text-neutral-800 dark:border-white/[0.1] dark:bg-white/[0.06] dark:text-neutral-400 dark:hover:bg-white/[0.12] dark:hover:text-neutral-200"
              >
                ⌘K
              </button>
            )}
          </div>
        </form>

        {/* Single Neat Row of 6 Minimalist Pinned Favorite Tiles */}
        <div className="mt-9 w-full">
          <div className="grid grid-cols-3 gap-3 sm:grid-cols-6">
            {favorites.slice(0, 6).map((fav) => (
              <button
                key={fav.id}
                type="button"
                onClick={() => onNavigate(fav.url)}
                aria-label={`Open favorite ${fav.title}`}
                style={{ borderRadius: `${radius.px}px` }}
                className="group flex flex-col items-center gap-2 border border-black/[0.06] bg-white/55 px-2 py-3.5 text-center transition-snappy hover:-translate-y-0.5 hover:border-black/[0.13] hover:bg-white/90 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-blue-500 dark:border-white/[0.07] dark:bg-white/[0.035] dark:hover:border-white/[0.16] dark:hover:bg-white/[0.075]"
              >
                <span
                  style={{ borderRadius: `${radius.innerPx}px` }}
                  className="flex h-9 w-9 items-center justify-center bg-black/[0.04] transition-snappy group-hover:bg-black/[0.07] dark:bg-white/[0.06] dark:group-hover:bg-white/[0.11]"
                >
                  <TabFavicon
                    faviconKey={fav.faviconKey}
                    logoId={config.logoId}
                    paletteId={config.paletteId}
                    size={16}
                  />
                </span>
                <span className="max-w-full truncate text-[11.5px] font-medium text-neutral-700 dark:text-neutral-300">
                  {fav.title}
                </span>
              </button>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
};
