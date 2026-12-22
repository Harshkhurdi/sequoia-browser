import React, { useEffect, useMemo, useRef, useState } from 'react';
import { ArrowRight, Command, CornerDownLeft, Search, SlidersHorizontal } from 'lucide-react';
import type { BrowserTab, CommandItem, DesignConfig, FavoriteTile } from '../types/browser';
import { buildCommandResults } from '../lib/browserEngine';
import { CORNER_RADIUS_SPECS, PALETTE_SPECS } from '../lib/designSpec';
import { TabFavicon } from './BrandLogo';

interface CommandPaletteProps {
  open: boolean;
  openInNewTab: boolean;
  tabs: BrowserTab[];
  favorites: FavoriteTile[];
  config: DesignConfig;
  onClose: () => void;
  onSelectTab: (tabId: string) => void;
  onNavigate: (input: string, inNewTab: boolean) => void;
  onAction: (actionId: NonNullable<CommandItem['actionId']>) => void;
}

export const CommandPalette: React.FC<CommandPaletteProps> = ({
  open,
  openInNewTab,
  tabs,
  favorites,
  config,
  onClose,
  onSelectTab,
  onNavigate,
  onAction,
}) => {
  const [query, setQuery] = useState('');
  const [selectedIndex, setSelectedIndex] = useState(0);
  const inputRef = useRef<HTMLInputElement>(null);

  const results = useMemo(
    () => buildCommandResults(query, tabs, favorites),
    [query, tabs, favorites]
  );

  useEffect(() => {
    if (open) {
      setQuery('');
      setSelectedIndex(0);
      window.setTimeout(() => inputRef.current?.focus(), 10);
    }
  }, [open]);

  useEffect(() => {
    setSelectedIndex(0);
  }, [query]);

  if (!open) return null;

  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];
  const palette = PALETTE_SPECS[config.paletteId];
  const accentSoft = config.theme === 'dark' ? palette.accentSoftDark : palette.accentSoftLight;

  const executeItem = (item: CommandItem) => {
    if (item.kind === 'open-tab' && item.tabId) {
      onSelectTab(item.tabId);
    } else if ((item.kind === 'navigate' || item.kind === 'favorite') && item.url) {
      onNavigate(item.url, openInNewTab);
    } else if (item.kind === 'action' && item.actionId) {
      onAction(item.actionId);
    }
    onClose();
  };

  const handleKeyDown = (e: React.KeyboardEvent) => {
    if (e.key === 'Escape') {
      e.preventDefault();
      onClose();
      return;
    }
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      setSelectedIndex((prev) => (results.length > 0 ? (prev + 1) % results.length : 0));
      return;
    }
    if (e.key === 'ArrowUp') {
      e.preventDefault();
      setSelectedIndex((prev) =>
        results.length > 0 ? (prev - 1 + results.length) % results.length : 0
      );
      return;
    }
    if (e.key === 'Enter') {
      e.preventDefault();
      const target = results[selectedIndex];
      if (target) {
        executeItem(target);
      } else if (query.trim()) {
        onNavigate(query.trim(), openInNewTab);
        onClose();
      }
    }
  };

  return (
    <div
      role="dialog"
      aria-modal="true"
      aria-label="Command Bar"
      className="absolute inset-0 z-40 flex items-start justify-center bg-black/25 px-4 pt-[11%] backdrop-blur-[2px] dark:bg-black/45"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        style={{ borderRadius: `${Math.max(radius.px + 2, 12)}px` }}
        className="w-full max-w-[560px] overflow-hidden border border-black/[0.12] bg-white/88 shadow-[0_24px_64px_rgba(0,0,0,0.28)] backdrop-blur-2xl dark:border-white/[0.14] dark:bg-[#191A20]/90 dark:shadow-[0_28px_80px_rgba(0,0,0,0.62)]"
      >
        <div className="flex items-center border-b border-black/[0.07] px-4 py-3.5 dark:border-white/[0.08]">
          <Search size={16} strokeWidth={1.9} className="mr-3 shrink-0 text-neutral-400" />
          <input
            ref={inputRef}
            type="text"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={handleKeyDown}
            placeholder={
              openInNewTab
                ? 'Open URL in new tab or switch to an open tab...'
                : 'Type a URL, search, or switch open tabs...'
            }
            aria-label="Command Bar input"
            className="w-full bg-transparent text-[14.5px] text-neutral-900 placeholder:text-neutral-400 focus:outline-none dark:text-neutral-100 dark:placeholder:text-neutral-500"
          />
          <button
            type="button"
            onClick={onClose}
            aria-label="Close Command Bar"
            className="ml-2 shrink-0 rounded border border-black/[0.08] px-1.5 py-0.5 font-sf-mono text-[10.5px] text-neutral-500 hover:bg-black/[0.05] dark:border-white/[0.1] dark:text-neutral-400 dark:hover:bg-white/[0.08]"
          >
            ESC
          </button>
        </div>

        <div className="max-h-[320px] overflow-y-auto p-1.5 macos-scroll" role="listbox">
          {results.map((item, idx) => {
            const isSelected = idx === selectedIndex;
            return (
              <button
                key={item.id}
                type="button"
                role="option"
                aria-selected={isSelected}
                onMouseEnter={() => setSelectedIndex(idx)}
                onClick={() => executeItem(item)}
                style={{
                  borderRadius: `${radius.innerPx}px`,
                  backgroundColor: isSelected ? accentSoft : undefined,
                }}
                className="flex w-full items-center justify-between gap-3 px-3 py-2 text-left transition-snappy"
              >
                <div className="flex min-w-0 items-center gap-2.5">
                  <span className="flex h-6 w-6 shrink-0 items-center justify-center rounded-md bg-black/[0.045] text-neutral-600 dark:bg-white/[0.07] dark:text-neutral-300">
                    {item.kind === 'action' ? (
                      <SlidersHorizontal size={12.5} />
                    ) : item.kind === 'navigate' ? (
                      <ArrowRight size={13} />
                    ) : (
                      <TabFavicon
                        faviconKey={item.faviconKey ?? 'search'}
                        logoId={config.logoId}
                        paletteId={config.paletteId}
                        size={13}
                      />
                    )}
                  </span>
                  <div className="min-w-0">
                    <p className="truncate text-[13px] font-medium text-neutral-900 dark:text-neutral-100">
                      {item.title}
                    </p>
                    <p className="truncate text-[11px] text-neutral-500 dark:text-neutral-400">
                      {item.subtitle}
                    </p>
                  </div>
                </div>

                <span className="shrink-0 text-[11px] text-neutral-400 dark:text-neutral-500">
                  {item.kind === 'open-tab'
                    ? 'Switch Tab'
                    : item.kind === 'favorite'
                      ? 'Favorite'
                      : item.kind === 'action'
                        ? 'Command'
                        : openInNewTab
                          ? 'New Tab'
                          : 'Go'}
                </span>
              </button>
            );
          })}
        </div>

        <div className="flex items-center justify-between border-t border-black/[0.06] px-4 py-2 text-[11px] text-neutral-400 dark:border-white/[0.07] dark:text-neutral-500">
          <div className="flex items-center gap-3">
            <span className="inline-flex items-center gap-1">
              <CornerDownLeft size={11} /> Select
            </span>
            <span>↑↓ Navigate</span>
          </div>
          <span className="inline-flex items-center gap-1 font-sf-mono text-[10.5px]">
            <Command size={10.5} />K
          </span>
        </div>
      </div>
    </div>
  );
};
