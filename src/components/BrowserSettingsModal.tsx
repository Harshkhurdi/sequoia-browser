import React, { useEffect } from 'react';
import { Moon, PanelLeft, PanelTop, Sun, X } from 'lucide-react';
import type { DesignConfig, NewTabMode } from '../types/browser';
import { CORNER_RADIUS_SPECS, isTopTabLayout, PALETTE_SPECS } from '../lib/designSpec';

interface BrowserSettingsModalProps {
  open: boolean;
  config: DesignConfig;
  onClose: () => void;
  onToggleTabPosition: () => void;
  onUpdate: (patch: Partial<DesignConfig>) => void;
}

export const BrowserSettingsModal: React.FC<BrowserSettingsModalProps> = ({
  open,
  config,
  onClose,
  onToggleTabPosition,
  onUpdate,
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

  const tabsOnTop = isTopTabLayout(config.tabArchitecture);
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];
  const palette = PALETTE_SPECS[config.paletteId];
  const accentColor = config.theme === 'dark' ? palette.accentDark : palette.accentLight;
  const accentSoft = config.theme === 'dark' ? palette.accentSoftDark : palette.accentSoftLight;

  return (
    <div
      role="dialog"
      aria-modal="true"
      aria-label="Browser Settings"
      className="absolute inset-0 z-40 flex items-center justify-center bg-black/25 px-4 backdrop-blur-[2px] dark:bg-black/45"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        style={{ borderRadius: `${Math.max(radius.px + 4, 14)}px` }}
        className="w-full max-w-[440px] overflow-hidden border border-black/[0.12] bg-white/92 text-neutral-900 shadow-[0_24px_64px_rgba(0,0,0,0.26)] backdrop-blur-2xl dark:border-white/[0.13] dark:bg-[#181920]/94 dark:text-neutral-100 dark:shadow-[0_28px_80px_rgba(0,0,0,0.65)]"
      >
        {/* Header */}
        <div className="flex items-center justify-between border-b border-black/[0.07] px-5 py-3.5 dark:border-white/[0.08]">
          <div>
            <h2 className="text-[13.5px] font-semibold tracking-[-0.015em]">Settings</h2>
            <p className="text-[11px] text-neutral-500 dark:text-neutral-400">
              Tabs, layout &amp; appearance
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            aria-label="Close Settings"
            className="flex h-6 w-6 items-center justify-center rounded-md text-neutral-400 transition-snappy hover:bg-black/[0.06] hover:text-neutral-800 dark:hover:bg-white/[0.1] dark:hover:text-white"
          >
            <X size={14} />
          </button>
        </div>

        <div className="space-y-4 p-5">
          {/* Featured Feature: Move Tabs from Side to Top Toggle */}
          <div
            style={{ borderRadius: `${radius.px}px` }}
            className="border border-black/[0.07] bg-black/[0.025] p-3.5 dark:border-white/[0.08] dark:bg-white/[0.035]"
          >
            <div className="flex items-center justify-between gap-4">
              <div className="min-w-0">
                <p className="text-[13px] font-semibold tracking-[-0.01em] text-neutral-900 dark:text-white">
                  Move Tabs to Top
                </p>
                <p className="mt-0.5 text-[11.5px] leading-snug text-neutral-500 dark:text-neutral-400">
                  {tabsOnTop
                    ? 'Tabs are docked along the top bar. Switch off to return to the side.'
                    : 'Tabs are in the vertical sidebar. Switch on to move tabs to the top.'}
                </p>
              </div>

              <button
                type="button"
                role="switch"
                aria-checked={tabsOnTop}
                aria-label="Move Tabs to Top"
                onClick={onToggleTabPosition}
                style={{
                  backgroundColor: tabsOnTop ? accentColor : undefined,
                }}
                className={`relative h-[22px] w-[40px] shrink-0 rounded-full transition-snappy focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-blue-500 ${
                  tabsOnTop ? '' : 'bg-black/15 dark:bg-white/18'
                }`}
              >
                <span
                  className={`block h-[16px] w-[16px] rounded-full bg-white shadow-xs transition-snappy dark:bg-neutral-950 ${
                    tabsOnTop ? 'translate-x-[21px]' : 'translate-x-[3px]'
                  }`}
                />
              </button>
            </div>

            {/* Visual Side vs Top Selector Preview */}
            <div className="mt-3 grid grid-cols-2 gap-2">
              <button
                type="button"
                onClick={() =>
                  onUpdate({ tabArchitecture: 'vertical-sidebar', sidebarCollapsed: false })
                }
                aria-pressed={!tabsOnTop}
                style={{
                  borderRadius: `${radius.innerPx}px`,
                  backgroundColor: !tabsOnTop ? accentSoft : undefined,
                }}
                className={`flex items-center gap-2 border px-3 py-2 text-left text-[11.5px] font-medium transition-snappy ${
                  !tabsOnTop
                    ? 'border-black/[0.14] text-neutral-950 dark:border-white/[0.18] dark:text-white'
                    : 'border-black/[0.06] text-neutral-500 hover:bg-black/[0.03] hover:text-neutral-800 dark:border-white/[0.07] dark:text-neutral-400 dark:hover:bg-white/[0.04] dark:hover:text-neutral-200'
                }`}
              >
                <PanelLeft size={14} className="shrink-0 opacity-85" />
                <span>Side Bar</span>
              </button>

              <button
                type="button"
                onClick={() => onUpdate({ tabArchitecture: config.preferredTopLayout })}
                aria-pressed={tabsOnTop}
                style={{
                  borderRadius: `${radius.innerPx}px`,
                  backgroundColor: tabsOnTop ? accentSoft : undefined,
                }}
                className={`flex items-center gap-2 border px-3 py-2 text-left text-[11.5px] font-medium transition-snappy ${
                  tabsOnTop
                    ? 'border-black/[0.14] text-neutral-950 dark:border-white/[0.18] dark:text-white'
                    : 'border-black/[0.06] text-neutral-500 hover:bg-black/[0.03] hover:text-neutral-800 dark:border-white/[0.07] dark:text-neutral-400 dark:hover:bg-white/[0.04] dark:hover:text-neutral-200'
                }`}
              >
                <PanelTop size={14} className="shrink-0 opacity-85" />
                <span>Top Bar</span>
              </button>
            </div>

            {/* Optional Top Bar Density Style when Tabs are on Top */}
            {tabsOnTop && (
              <div className="mt-3 flex items-center justify-between border-t border-black/[0.06] pt-2.5 dark:border-white/[0.07]">
                <span className="text-[11.5px] text-neutral-500 dark:text-neutral-400">
                  Top Bar Style
                </span>
                <div className="flex items-center gap-0.5 rounded-md bg-black/[0.05] p-0.5 dark:bg-white/[0.07]">
                  {(
                    [
                      ['compact-top', 'Compact'],
                      ['classic-top', 'Classic'],
                    ] as const
                  ).map(([arch, label]) => (
                    <button
                      key={arch}
                      type="button"
                      onClick={() =>
                        onUpdate({ tabArchitecture: arch, preferredTopLayout: arch })
                      }
                      aria-pressed={config.tabArchitecture === arch}
                      className={`rounded px-2.5 py-0.5 text-[11px] font-medium transition-snappy ${
                        config.tabArchitecture === arch
                          ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.16] dark:text-white'
                          : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                      }`}
                    >
                      {label}
                    </button>
                  ))}
                </div>
              </div>
            )}
          </div>

          {/* Secondary Browser Settings */}
          <div className="space-y-3 border-t border-black/[0.06] pt-3.5 dark:border-white/[0.07]">
            <div className="flex items-center justify-between">
              <span className="text-[12px] font-medium text-neutral-700 dark:text-neutral-300">
                New Tab Opens
              </span>
              <div className="flex items-center gap-0.5 rounded-lg bg-black/[0.05] p-0.5 dark:bg-white/[0.07]">
                {(
                  [
                    ['start-page', 'Start Page'],
                    ['command-bar', 'Command Bar'],
                  ] as Array<[NewTabMode, string]>
                ).map(([mode, label]) => (
                  <button
                    key={mode}
                    type="button"
                    onClick={() => onUpdate({ newTabMode: mode })}
                    aria-pressed={config.newTabMode === mode}
                    className={`rounded-md px-2.5 py-1 text-[11px] font-medium transition-snappy ${
                      config.newTabMode === mode
                        ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.16] dark:text-white'
                        : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                    }`}
                  >
                    {label}
                  </button>
                ))}
              </div>
            </div>

            <div className="flex items-center justify-between">
              <span className="text-[12px] font-medium text-neutral-700 dark:text-neutral-300">
                Appearance
              </span>
              <div className="flex items-center gap-0.5 rounded-lg bg-black/[0.05] p-0.5 dark:bg-white/[0.07]">
                <button
                  type="button"
                  onClick={() => onUpdate({ theme: 'light' })}
                  aria-pressed={config.theme === 'light'}
                  className={`flex items-center gap-1 rounded-md px-2.5 py-1 text-[11px] font-medium transition-snappy ${
                    config.theme === 'light'
                      ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.16] dark:text-white'
                      : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                  }`}
                >
                  <Sun size={11} />
                  <span>Light</span>
                </button>
                <button
                  type="button"
                  onClick={() => onUpdate({ theme: 'dark' })}
                  aria-pressed={config.theme === 'dark'}
                  className={`flex items-center gap-1 rounded-md px-2.5 py-1 text-[11px] font-medium transition-snappy ${
                    config.theme === 'dark'
                      ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.16] dark:text-white'
                      : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                  }`}
                >
                  <Moon size={11} />
                  <span>Dark</span>
                </button>
              </div>
            </div>
          </div>
        </div>

        {/* Quiet Footer Shortcut */}
        <div className="flex items-center justify-between border-t border-black/[0.06] px-5 py-2.5 text-[11px] text-neutral-400 dark:border-white/[0.07] dark:text-neutral-500">
          <span>All open tabs stay preserved when switching layout</span>
          <span className="font-sf-mono text-[10.5px]">⌘,</span>
        </div>
      </div>
    </div>
  );
};
