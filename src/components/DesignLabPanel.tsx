import React, { useState } from 'react';
import { Check, Download, Moon, SlidersHorizontal, Sun, X } from 'lucide-react';
import type {
  CornerRadiusId,
  DesignConfig,
  NewTabMode,
  PaletteId,
  TabArchitecture,
  VibrancyId,
} from '../types/browser';
import {
  buildDesignSpecJson,
  buildStandaloneLogoSvg,
  CORNER_RADIUS_SPECS,
  LOGO_CONCEPTS,
  PALETTE_SPECS,
  VIBRANCY_SPECS,
} from '../lib/designSpec';
import { BrandLogo } from './BrandLogo';

interface DesignLabPanelProps {
  config: DesignConfig;
  onUpdate: (patch: Partial<DesignConfig>) => void;
}

function triggerFileDownload(filename: string, content: string, mimeType: string) {
  const blob = new Blob([content], { type: mimeType });
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.href = url;
  link.download = filename;
  document.body.appendChild(link);
  link.click();
  document.body.removeChild(link);
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export const DesignLabPanel: React.FC<DesignLabPanelProps> = ({ config, onUpdate }) => {
  const [open, setOpen] = useState(false);
  const [exported, setExported] = useState(false);

  const activeVibrancy = VIBRANCY_SPECS[config.vibrancyId];
  const activePalette = PALETTE_SPECS[config.paletteId];

  const handleExport = () => {
    const spec = buildDesignSpecJson(config);
    const svg = buildStandaloneLogoSvg(config.logoId, config.paletteId);

    triggerFileDownload(
      'design-spec.json',
      JSON.stringify(spec, null, 2),
      'application/json;charset=utf-8'
    );
    window.setTimeout(() => {
      triggerFileDownload(`${config.logoId}-icon.svg`, svg, 'image/svg+xml;charset=utf-8');
    }, 180);

    setExported(true);
    window.setTimeout(() => setExported(false), 2400);
  };

  return (
    <div className="fixed bottom-4 right-4 z-50 flex flex-col items-end">
      {open && (
        <section
          aria-label="Design Lab controls"
          className="mb-2.5 w-[344px] max-h-[calc(100vh-110px)] overflow-y-auto rounded-[14px] border border-black/[0.12] bg-white/90 p-4 text-neutral-900 shadow-[0_20px_54px_rgba(0,0,0,0.22)] backdrop-blur-2xl dark:border-white/[0.13] dark:bg-[#17181E]/92 dark:text-neutral-100 dark:shadow-[0_24px_64px_rgba(0,0,0,0.6)] macos-scroll"
        >
          {/* Header */}
          <div className="flex items-center justify-between border-b border-black/[0.07] pb-3 dark:border-white/[0.08]">
            <div>
              <h2 className="text-[13px] font-semibold tracking-[-0.01em]">Design Lab</h2>
              <p className="text-[11px] text-neutral-500 dark:text-neutral-400">
                SwiftUI + WebKit live token studio
              </p>
            </div>
            <button
              type="button"
              onClick={() => setOpen(false)}
              aria-label="Collapse Design Lab"
              className="flex h-6 w-6 items-center justify-center rounded-md text-neutral-400 transition-snappy hover:bg-black/[0.06] hover:text-neutral-800 dark:hover:bg-white/[0.1] dark:hover:text-white"
            >
              <X size={13.5} />
            </button>
          </div>

          <div className="mt-3.5 space-y-4">
            {/* Appearance Mode */}
            <div className="flex items-center justify-between">
              <span className="text-[11.5px] font-medium text-neutral-600 dark:text-neutral-300">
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
                  <Sun size={11.5} />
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
                  <Moon size={11.5} />
                  <span>Dark</span>
                </button>
              </div>
            </div>

            {/* Tab Architecture */}
            <div>
              <span className="block text-[11.5px] font-medium text-neutral-600 dark:text-neutral-300">
                Tab Architecture
              </span>
              <div className="mt-1.5 grid grid-cols-3 gap-1 rounded-lg bg-black/[0.05] p-0.5 dark:bg-white/[0.07]">
                {(
                  [
                    ['vertical-sidebar', 'Sidebar'],
                    ['compact-top', 'Compact'],
                    ['classic-top', 'Classic'],
                  ] as Array<[TabArchitecture, string]>
                ).map(([id, label]) => (
                  <button
                    key={id}
                    type="button"
                    onClick={() =>
                      onUpdate(
                        id === 'vertical-sidebar'
                          ? { tabArchitecture: id }
                          : { tabArchitecture: id, preferredTopLayout: id }
                      )
                    }
                    aria-pressed={config.tabArchitecture === id}
                    className={`rounded-md py-1.5 text-[11px] font-medium transition-snappy whitespace-nowrap ${
                      config.tabArchitecture === id
                        ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.16] dark:text-white'
                        : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                    }`}
                  >
                    {label}
                  </button>
                ))}
              </div>
            </div>

            {/* New Tab Behavior */}
            <div>
              <span className="block text-[11.5px] font-medium text-neutral-600 dark:text-neutral-300">
                New Tab Trigger
              </span>
              <div className="mt-1.5 grid grid-cols-2 gap-1 rounded-lg bg-black/[0.05] p-0.5 dark:bg-white/[0.07]">
                {(
                  [
                    ['start-page', 'Start Page'],
                    ['command-bar', 'Command Bar'],
                  ] as Array<[NewTabMode, string]>
                ).map(([id, label]) => (
                  <button
                    key={id}
                    type="button"
                    onClick={() => onUpdate({ newTabMode: id })}
                    aria-pressed={config.newTabMode === id}
                    className={`rounded-md py-1.5 text-[11px] font-medium transition-snappy whitespace-nowrap ${
                      config.newTabMode === id
                        ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.16] dark:text-white'
                        : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                    }`}
                  >
                    {label}
                  </button>
                ))}
              </div>
            </div>

            {/* Logo & Icon Studio */}
            <div>
              <div className="flex items-center justify-between">
                <span className="text-[11.5px] font-medium text-neutral-600 dark:text-neutral-300">
                  Logo &amp; Icon Studio
                </span>
                <span className="font-sf-mono text-[10px] text-neutral-400">
                  Squircle · 16px Mono
                </span>
              </div>
              <div className="mt-1.5 grid grid-cols-2 gap-1.5">
                {LOGO_CONCEPTS.map((logo) => {
                  const isActive = config.logoId === logo.id;
                  return (
                    <button
                      key={logo.id}
                      type="button"
                      onClick={() => onUpdate({ logoId: logo.id })}
                      aria-pressed={isActive}
                      className={`flex items-center gap-2 rounded-lg border px-2 py-2 text-left transition-snappy ${
                        isActive
                          ? 'border-black/25 bg-black/[0.05] dark:border-white/25 dark:bg-white/[0.1]'
                          : 'border-black/[0.07] bg-transparent hover:bg-black/[0.03] dark:border-white/[0.07] dark:hover:bg-white/[0.04]'
                      }`}
                    >
                      <BrandLogo
                        logoId={logo.id}
                        paletteId={config.paletteId}
                        theme={config.theme}
                        variant="squircle"
                        size={26}
                        className="shrink-0"
                      />
                      <div className="min-w-0 flex-1">
                        <div className="flex items-center justify-between gap-1">
                          <span className="truncate text-[11px] font-medium">{logo.name}</span>
                          <BrandLogo
                            logoId={logo.id}
                            paletteId={config.paletteId}
                            variant="mono"
                            size={11}
                            className="shrink-0 opacity-60"
                          />
                        </div>
                      </div>
                    </button>
                  );
                })}
              </div>
            </div>

            {/* Color Palette */}
            <div>
              <div className="flex items-center justify-between">
                <span className="text-[11.5px] font-medium text-neutral-600 dark:text-neutral-300">
                  Palette
                </span>
                <span className="text-[10.5px] text-neutral-400">{activePalette.name}</span>
              </div>
              <div className="mt-1.5 flex items-center gap-2">
                {(Object.keys(PALETTE_SPECS) as PaletteId[]).map((pid) => {
                  const p = PALETTE_SPECS[pid];
                  const isSelected = config.paletteId === pid;
                  return (
                    <button
                      key={pid}
                      type="button"
                      onClick={() => onUpdate({ paletteId: pid })}
                      aria-label={`Select ${p.name} palette`}
                      aria-pressed={isSelected}
                      title={p.name}
                      className={`flex h-7 w-7 items-center justify-center rounded-full border transition-snappy ${
                        isSelected
                          ? 'scale-105 border-neutral-900 dark:border-white'
                          : 'border-black/15 hover:scale-105 dark:border-white/15'
                      }`}
                    >
                      <span
                        style={{ backgroundColor: p.swatchHex }}
                        className="h-5 w-5 rounded-full"
                      />
                    </button>
                  );
                })}
              </div>
            </div>

            {/* Glass Vibrancy */}
            <div>
              <div className="flex items-center justify-between">
                <span className="text-[11.5px] font-medium text-neutral-600 dark:text-neutral-300">
                  Glass Vibrancy
                </span>
                <span className="font-sf-mono text-[10px] text-neutral-400">
                  {activeVibrancy.swiftUiMaterial}
                </span>
              </div>
              <div className="mt-1.5 grid grid-cols-3 gap-1 rounded-lg bg-black/[0.05] p-0.5 dark:bg-white/[0.07]">
                {(Object.keys(VIBRANCY_SPECS) as VibrancyId[]).map((vid) => (
                  <button
                    key={vid}
                    type="button"
                    onClick={() => onUpdate({ vibrancyId: vid })}
                    aria-pressed={config.vibrancyId === vid}
                    className={`rounded-md py-1.5 text-[11px] font-medium transition-snappy whitespace-nowrap ${
                      config.vibrancyId === vid
                        ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.16] dark:text-white'
                        : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                    }`}
                  >
                    {vid === 'solid-minimal' ? 'Solid' : VIBRANCY_SPECS[vid].label}
                  </button>
                ))}
              </div>
            </div>

            {/* Corner Precision */}
            <div>
              <div className="flex items-center justify-between">
                <span className="text-[11.5px] font-medium text-neutral-600 dark:text-neutral-300">
                  Corner Precision
                </span>
                <span className="font-sf-mono text-[10px] text-neutral-400 tabular-nums">
                  {CORNER_RADIUS_SPECS[config.cornerRadiusId].px}px
                </span>
              </div>
              <div className="mt-1.5 grid grid-cols-3 gap-1 rounded-lg bg-black/[0.05] p-0.5 dark:bg-white/[0.07]">
                {(Object.keys(CORNER_RADIUS_SPECS) as CornerRadiusId[]).map((rid) => {
                  const r = CORNER_RADIUS_SPECS[rid];
                  return (
                    <button
                      key={rid}
                      type="button"
                      onClick={() => onUpdate({ cornerRadiusId: rid })}
                      aria-pressed={config.cornerRadiusId === rid}
                      className={`rounded-md py-1.5 text-[11px] font-medium transition-snappy whitespace-nowrap ${
                        config.cornerRadiusId === rid
                          ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.16] dark:text-white'
                          : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                      }`}
                    >
                      {r.label} {r.px}
                    </button>
                  );
                })}
              </div>
            </div>

            {/* Start Page Clock Toggle */}
            <div className="flex items-center justify-between border-t border-black/[0.06] pt-3 dark:border-white/[0.07]">
              <span className="text-[11.5px] font-medium text-neutral-600 dark:text-neutral-300">
                Start Page Clock
              </span>
              <button
                type="button"
                role="switch"
                aria-checked={config.showStartClock}
                onClick={() => onUpdate({ showStartClock: !config.showStartClock })}
                className={`relative h-5 w-9 rounded-full transition-snappy ${
                  config.showStartClock
                    ? 'bg-neutral-900 dark:bg-white'
                    : 'bg-black/15 dark:bg-white/15'
                }`}
              >
                <span
                  className={`block h-3.5 w-3.5 rounded-full bg-white shadow-xs transition-snappy dark:bg-neutral-950 ${
                    config.showStartClock ? 'translate-x-[18px]' : 'translate-x-[3px]'
                  }`}
                />
              </button>
            </div>

            {/* Export Design Spec Button */}
            <button
              type="button"
              onClick={handleExport}
              className="flex w-full items-center justify-center gap-2 rounded-lg bg-neutral-900 px-3.5 py-2.5 text-[12px] font-medium text-white transition-snappy hover:bg-neutral-800 dark:bg-white dark:text-neutral-950 dark:hover:bg-neutral-200"
            >
              {exported ? <Check size={13.5} /> : <Download size={13.5} />}
              <span>{exported ? 'Exported JSON + SVG' : 'Export Design Spec'}</span>
            </button>
          </div>
        </section>
      )}

      {/* Collapsible Floating Pill Trigger */}
      <button
        type="button"
        onClick={() => setOpen((v) => !v)}
        aria-expanded={open}
        aria-label={open ? 'Close Design Lab' : 'Open Design Lab'}
        className="flex items-center gap-2 rounded-full border border-black/[0.12] bg-white/80 px-3.5 py-2 text-[12px] font-medium text-neutral-900 shadow-[0_8px_28px_rgba(0,0,0,0.16)] backdrop-blur-2xl transition-snappy hover:bg-white/95 dark:border-white/[0.15] dark:bg-[#191A20]/82 dark:text-neutral-100 dark:shadow-[0_12px_32px_rgba(0,0,0,0.48)] dark:hover:bg-[#22242C]/92"
      >
        <SlidersHorizontal size={13.5} className="shrink-0 opacity-80" />
        <span className="whitespace-nowrap">Design Lab</span>
      </button>
    </div>
  );
};
