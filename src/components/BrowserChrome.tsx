import React, { useEffect, useState } from 'react';
import {
  ChevronLeft,
  ChevronRight,
  Lock,
  Music2,
  PanelLeft,
  Pin,
  PinOff,
  Plus,
  RotateCw,
  Search,
  Settings,
  VolumeX,
  X,
} from 'lucide-react';
import type { BrowserTab, DesignConfig, SpaceId } from '../types/browser';
import type { MusicPlaybackState } from '../lib/musicPlayer';
import { extractDomain, formatDisplayUrl, SPACES } from '../lib/browserEngine';
import { CORNER_RADIUS_SPECS, PALETTE_SPECS, VIBRANCY_SPECS } from '../lib/designSpec';
import { BrandLogo, TabFavicon } from './BrandLogo';
import { SidebarMiniPlayer } from './MusicPlayerPopover';

interface TrafficLightsProps {
  onMinimize: () => void;
  onToggleExpand: () => void;
  expanded: boolean;
}

export const TrafficLights: React.FC<TrafficLightsProps> = ({
  onMinimize,
  onToggleExpand,
  expanded,
}) => {
  return (
    <div className="group flex shrink-0 items-center gap-[7px]">
      <button
        type="button"
        onClick={onMinimize}
        aria-label="Close browser window to Dock"
        className="flex h-[12px] w-[12px] items-center justify-center rounded-full bg-[#FF5F56] ring-1 ring-black/15 transition-snappy hover:brightness-95"
      >
        <span className="text-[8px] font-bold leading-none text-black/60 opacity-0 group-hover:opacity-100">
          ×
        </span>
      </button>
      <button
        type="button"
        onClick={onMinimize}
        aria-label="Minimize browser window"
        className="flex h-[12px] w-[12px] items-center justify-center rounded-full bg-[#FFBD2E] ring-1 ring-black/15 transition-snappy hover:brightness-95"
      >
        <span className="text-[8px] font-bold leading-none text-black/60 opacity-0 group-hover:opacity-100">
          –
        </span>
      </button>
      <button
        type="button"
        onClick={onToggleExpand}
        aria-label={expanded ? 'Restore standard window size' : 'Expand browser window'}
        className="flex h-[12px] w-[12px] items-center justify-center rounded-full bg-[#27C93F] ring-1 ring-black/15 transition-snappy hover:brightness-95"
      >
        <span className="text-[7px] font-bold leading-none text-black/60 opacity-0 group-hover:opacity-100">
          +
        </span>
      </button>
    </div>
  );
};

const AudioIndicator: React.FC<{
  isMuted: boolean;
  tabTitle: string;
  accentColor: string;
  onToggleMute: (e: React.MouseEvent) => void;
}> = ({ isMuted, tabTitle, accentColor, onToggleMute }) => (
  <button
    type="button"
    onClick={onToggleMute}
    title={isMuted ? 'Unmute tab audio' : 'Mute tab audio'}
    aria-label={isMuted ? `Unmute ${tabTitle}` : `Mute ${tabTitle}`}
    className="flex h-4 w-4 shrink-0 items-center justify-center rounded transition-snappy hover:bg-black/10 dark:hover:bg-white/15"
  >
    {isMuted ? (
      <VolumeX size={11} className="text-neutral-400" />
    ) : (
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
  </button>
);

interface InlineAddressBarProps {
  activeTab: BrowserTab;
  config: DesignConfig;
  compact?: boolean;
  onNavigate: (input: string) => void;
  onOpenCommandBar: () => void;
  inputRef?: React.RefObject<HTMLInputElement | null>;
}

const InlineAddressBar: React.FC<InlineAddressBarProps> = ({
  activeTab,
  config,
  compact = false,
  onNavigate,
  onOpenCommandBar,
  inputRef,
}) => {
  const [focused, setFocused] = useState(false);
  const [draft, setDraft] = useState(formatDisplayUrl(activeTab.url));

  useEffect(() => {
    if (!focused) {
      setDraft(formatDisplayUrl(activeTab.url));
    }
  }, [activeTab.id, activeTab.url, focused]);

  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    onNavigate(draft);
    setFocused(false);
    inputRef?.current?.blur();
  };

  return (
    <form onSubmit={handleSubmit} className={compact ? 'w-[220px] shrink-0 lg:w-[270px]' : 'w-full'}>
      <div
        style={{ borderRadius: `${radius.innerPx}px` }}
        className={`flex items-center border transition-snappy ${
          compact ? 'h-[28px] px-2.5' : 'h-[30px] px-2.5'
        } ${
          focused
            ? 'border-black/20 bg-white/95 shadow-xs dark:border-white/25 dark:bg-white/[0.11]'
            : 'border-black/[0.07] bg-black/[0.04] hover:bg-black/[0.065] dark:border-white/[0.08] dark:bg-white/[0.055] dark:hover:bg-white/[0.085]'
        }`}
      >
        {activeTab.url ? (
          <Lock size={11} className="mr-1.5 shrink-0 text-neutral-400 dark:text-neutral-500" />
        ) : (
          <Search size={11} className="mr-1.5 shrink-0 text-neutral-400 dark:text-neutral-500" />
        )}
        <input
          ref={inputRef}
          type="text"
          value={focused ? draft : activeTab.url ? extractDomain(activeTab.url) : ''}
          placeholder="Search or enter URL"
          aria-label="Address bar"
          onFocus={(e) => {
            setFocused(true);
            setDraft(formatDisplayUrl(activeTab.url));
            window.setTimeout(() => e.target.select(), 0);
          }}
          onBlur={() => setFocused(false)}
          onChange={(e) => setDraft(e.target.value)}
          className="min-w-0 flex-1 bg-transparent text-[12px] text-neutral-800 placeholder:text-neutral-400 focus:outline-none dark:text-neutral-200 dark:placeholder:text-neutral-500"
        />
        <button
          type="button"
          onClick={onOpenCommandBar}
          aria-label="Open Command Bar"
          title="Command Bar (⌘K)"
          className="ml-1 shrink-0 rounded px-1 font-sf-mono text-[10px] text-neutral-400 transition-snappy hover:bg-black/[0.06] hover:text-neutral-700 dark:text-neutral-500 dark:hover:bg-white/[0.1] dark:hover:text-neutral-200"
        >
          ⌘K
        </button>
      </div>
    </form>
  );
};

interface SharedChromeProps {
  tabs: BrowserTab[];
  activeTab: BrowserTab;
  activeSpace: SpaceId;
  config: DesignConfig;
  expanded: boolean;
  onMinimize: () => void;
  onToggleExpand: () => void;
  onSelectTab: (tabId: string) => void;
  onNewTab: () => void;
  onCloseTab: (tabId: string) => void;
  onTogglePin: (tabId: string) => void;
  onToggleMute: (tabId: string) => void;
  onReorderTabs: (sourceId: string, targetId: string) => void;
  onNavigate: (input: string) => void;
  onGoBack: () => void;
  onGoForward: () => void;
  onReload: () => void;
  onToggleSidebar: () => void;
  onSelectSpace: (spaceId: SpaceId) => void;
  onOpenCommandBar: () => void;
  onOpenSettings: () => void;
  music: MusicPlaybackState;
  onToggleMusicPlay: () => void;
  onOpenMusicPlayer: () => void;
  addressInputRef: React.RefObject<HTMLInputElement | null>;
}

export const VerticalSidebarChrome: React.FC<SharedChromeProps> = ({
  tabs,
  activeTab,
  activeSpace,
  config,
  expanded,
  onMinimize,
  onToggleExpand,
  onSelectTab,
  onNewTab,
  onCloseTab,
  onTogglePin,
  onToggleMute,
  onReorderTabs,
  onNavigate,
  onGoBack,
  onGoForward,
  onReload,
  onToggleSidebar,
  onSelectSpace,
  onOpenCommandBar,
  onOpenSettings,
  music,
  onToggleMusicPlay,
  onOpenMusicPlayer,
  addressInputRef,
}) => {
  const [draggedId, setDraggedId] = useState<string | null>(null);
  const vibrancy = VIBRANCY_SPECS[config.vibrancyId];
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];
  const palette = PALETTE_SPECS[config.paletteId];
  const accentColor = config.theme === 'dark' ? palette.accentDark : palette.accentLight;
  const accentSoft = config.theme === 'dark' ? palette.accentSoftDark : palette.accentSoftLight;

  const pinnedTabs = tabs.filter((t) => t.pinned);
  const spaceTabs = tabs.filter((t) => !t.pinned && t.spaceId === activeSpace);
  const canBack = activeTab.historyIndex > 0;
  const canForward = activeTab.historyIndex < activeTab.history.length - 1;

  if (config.sidebarCollapsed) {
    return (
      <div
        style={{
          backgroundColor:
            config.theme === 'dark' ? vibrancy.darkChromeBg : vibrancy.lightChromeBg,
          backdropFilter: `blur(${vibrancy.blurPx}px)`,
        }}
        className="flex h-[40px] w-full shrink-0 items-center justify-between gap-3 border-b border-black/[0.07] px-3.5 dark:border-white/[0.08]"
      >
        <div className="flex items-center gap-3">
          <TrafficLights
            onMinimize={onMinimize}
            onToggleExpand={onToggleExpand}
            expanded={expanded}
          />
          <button
            type="button"
            onClick={onToggleSidebar}
            aria-label="Expand sidebar"
            title="Show Sidebar (⌘B)"
            className="flex h-7 w-7 items-center justify-center rounded-md text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <PanelLeft size={15} />
          </button>
          <BrandLogo
            logoId={config.logoId}
            paletteId={config.paletteId}
            variant="mono"
            size={15}
            className="text-neutral-600 dark:text-neutral-300"
          />
        </div>
        <div className="w-full max-w-[380px]">
          <InlineAddressBar
            activeTab={activeTab}
            config={config}
            onNavigate={onNavigate}
            onOpenCommandBar={onOpenCommandBar}
            inputRef={addressInputRef}
          />
        </div>
        <div className="flex items-center gap-1">
          <button
            type="button"
            onClick={onNewTab}
            aria-label="New Tab"
            className="flex h-7 w-7 items-center justify-center rounded-md text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <Plus size={15} />
          </button>
          <button
            type="button"
            onClick={onOpenMusicPlayer}
            aria-label="Open Music Player"
            title="Music Player (⌘M)"
            className="flex h-7 w-7 items-center justify-center rounded-md text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            {music.isPlaying && !music.isMuted ? (
              <span className="flex h-2.5 items-end gap-[1.5px]" aria-hidden="true">
                <span style={{ backgroundColor: accentColor }} className="audio-bar-1 h-2.5 w-[2px] origin-bottom rounded-full" />
                <span style={{ backgroundColor: accentColor }} className="audio-bar-2 h-2.5 w-[2px] origin-bottom rounded-full" />
                <span style={{ backgroundColor: accentColor }} className="audio-bar-3 h-2.5 w-[2px] origin-bottom rounded-full" />
              </span>
            ) : (
              <Music2 size={13.5} />
            )}
          </button>
          <button
            type="button"
            onClick={onOpenSettings}
            aria-label="Open Settings"
            title="Settings (⌘,)"
            className="flex h-7 w-7 items-center justify-center rounded-md text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <Settings size={13.5} />
          </button>
        </div>
      </div>
    );
  }

  return (
    <aside
      aria-label="Browser sidebar"
      style={{
        backgroundColor: config.theme === 'dark' ? vibrancy.darkChromeBg : vibrancy.lightChromeBg,
        backdropFilter: `blur(${vibrancy.blurPx}px)`,
      }}
      className="flex h-full w-[216px] shrink-0 flex-col border-r border-black/[0.08] px-2.5 pb-2.5 pt-3 dark:border-white/[0.08]"
    >
      {/* Top Bar: Traffic Lights + Nav + Sidebar Toggle */}
      <div className="flex items-center justify-between px-1">
        <TrafficLights
          onMinimize={onMinimize}
          onToggleExpand={onToggleExpand}
          expanded={expanded}
        />
        <div className="flex items-center gap-0.5">
          <button
            type="button"
            onClick={onGoBack}
            disabled={!canBack}
            aria-label="Go back"
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 disabled:opacity-30 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <ChevronLeft size={14} />
          </button>
          <button
            type="button"
            onClick={onGoForward}
            disabled={!canForward}
            aria-label="Go forward"
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 disabled:opacity-30 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <ChevronRight size={14} />
          </button>
          <button
            type="button"
            onClick={onReload}
            aria-label="Reload page"
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <RotateCw size={12} />
          </button>
          <button
            type="button"
            onClick={onToggleSidebar}
            aria-label="Collapse sidebar"
            title="Collapse Sidebar (⌘B)"
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <PanelLeft size={13.5} />
          </button>
        </div>
      </div>

      {/* Inline Editable URL / Command Bar */}
      <div className="mt-3">
        <InlineAddressBar
          activeTab={activeTab}
          config={config}
          onNavigate={onNavigate}
          onOpenCommandBar={onOpenCommandBar}
          inputRef={addressInputRef}
        />
      </div>

      {/* Pinned Favorite / Pinned Tabs Strip */}
      {pinnedTabs.length > 0 && (
        <div
          className={`mt-3 grid gap-1.5 ${
            pinnedTabs.length === 1
              ? 'grid-cols-1'
              : pinnedTabs.length === 2
                ? 'grid-cols-2'
                : 'grid-cols-3'
          }`}
        >
          {pinnedTabs.map((tab) => {
            const isActive = tab.id === activeTab.id;
            return (
              <div
                key={tab.id}
                draggable
                onDragStart={() => setDraggedId(tab.id)}
                onDragOver={(e) => e.preventDefault()}
                onDrop={() => {
                  if (draggedId) onReorderTabs(draggedId, tab.id);
                  setDraggedId(null);
                }}
                onContextMenu={(e) => {
                  e.preventDefault();
                  onTogglePin(tab.id);
                }}
                style={{
                  borderRadius: `${radius.innerPx}px`,
                  backgroundColor: isActive ? accentSoft : undefined,
                }}
                className={`group relative flex h-9 items-center justify-center border transition-snappy ${
                  isActive
                    ? 'border-black/[0.12] dark:border-white/[0.15]'
                    : 'border-black/[0.05] bg-black/[0.03] hover:bg-black/[0.065] dark:border-white/[0.06] dark:bg-white/[0.04] dark:hover:bg-white/[0.08]'
                }`}
              >
                <button
                  type="button"
                  onClick={() => onSelectTab(tab.id)}
                  aria-label={`Pinned tab: ${tab.title}`}
                  title={`${tab.title} (Pinned)`}
                  className="flex h-full w-full items-center justify-center"
                >
                  <TabFavicon
                    faviconKey={tab.faviconKey}
                    logoId={config.logoId}
                    paletteId={config.paletteId}
                    size={15}
                  />
                </button>
                <button
                  type="button"
                  onClick={(e) => {
                    e.stopPropagation();
                    onTogglePin(tab.id);
                  }}
                  aria-label={`Unpin ${tab.title}`}
                  title="Unpin tab"
                  className="absolute right-0.5 top-0.5 flex h-4 w-4 items-center justify-center rounded bg-white/85 text-neutral-500 opacity-0 shadow-xs transition-snappy hover:text-neutral-900 group-hover:opacity-100 dark:bg-neutral-900/90 dark:text-neutral-300"
                >
                  <PinOff size={9} />
                </button>
              </div>
            );
          })}
        </div>
      )}

      <div className="my-2.5 h-px bg-black/[0.06] dark:bg-white/[0.07]" />

      {/* Open Tabs List */}
      <div className="flex-1 space-y-0.5 overflow-y-auto pr-0.5 macos-scroll" role="tablist" aria-label="Open tabs">
        {spaceTabs.map((tab) => {
          const isActive = tab.id === activeTab.id;
          return (
            <div
              key={tab.id}
              draggable
              onDragStart={() => setDraggedId(tab.id)}
              onDragOver={(e) => e.preventDefault()}
              onDrop={() => {
                if (draggedId) onReorderTabs(draggedId, tab.id);
                setDraggedId(null);
              }}
              onContextMenu={(e) => {
                e.preventDefault();
                onTogglePin(tab.id);
              }}
              style={{
                borderRadius: `${radius.innerPx}px`,
                backgroundColor: isActive ? accentSoft : undefined,
              }}
              className={`group flex h-[32px] items-center gap-2 px-2 transition-snappy ${
                isActive
                  ? 'text-neutral-950 dark:text-white'
                  : 'text-neutral-600 hover:bg-black/[0.045] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.055] dark:hover:text-neutral-200'
              }`}
            >
              <button
                type="button"
                role="tab"
                aria-selected={isActive}
                onClick={() => onSelectTab(tab.id)}
                className="flex min-w-0 flex-1 items-center gap-2 text-left"
              >
                <TabFavicon
                  faviconKey={tab.faviconKey}
                  logoId={config.logoId}
                  paletteId={config.paletteId}
                  size={13.5}
                />
                <span className="truncate text-[12.5px] font-medium">{tab.title}</span>
              </button>

              {tab.isPlayingAudio && (
                <AudioIndicator
                  isMuted={tab.isMuted}
                  tabTitle={tab.title}
                  accentColor={accentColor}
                  onToggleMute={(e) => {
                    e.stopPropagation();
                    onToggleMute(tab.id);
                  }}
                />
              )}

              <div className="flex shrink-0 items-center gap-0.5 opacity-0 transition-snappy group-hover:opacity-100 focus-within:opacity-100">
                <button
                  type="button"
                  onClick={(e) => {
                    e.stopPropagation();
                    onTogglePin(tab.id);
                  }}
                  aria-label={`Pin ${tab.title}`}
                  title="Pin tab"
                  className="flex h-5 w-5 items-center justify-center rounded text-neutral-400 hover:bg-black/[0.08] hover:text-neutral-800 dark:hover:bg-white/[0.12] dark:hover:text-white"
                >
                  <Pin size={10.5} />
                </button>
                <button
                  type="button"
                  onClick={(e) => {
                    e.stopPropagation();
                    onCloseTab(tab.id);
                  }}
                  aria-label={`Close ${tab.title}`}
                  title="Close tab"
                  className="flex h-5 w-5 items-center justify-center rounded text-neutral-400 hover:bg-black/[0.08] hover:text-neutral-800 dark:hover:bg-white/[0.12] dark:hover:text-white"
                >
                  <X size={11.5} />
                </button>
              </div>
            </div>
          );
        })}

        <button
          type="button"
          onClick={onNewTab}
          aria-label="New Tab"
          style={{ borderRadius: `${radius.innerPx}px` }}
          className="mt-1 flex h-[30px] w-full items-center gap-2 px-2 text-[12px] font-medium text-neutral-500 transition-snappy hover:bg-black/[0.045] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.055] dark:hover:text-neutral-200"
        >
          <Plus size={13.5} />
          <span>New Tab</span>
        </button>
      </div>

      {/* Frosted Mini Music Player */}
      <SidebarMiniPlayer
        music={music}
        config={config}
        onTogglePlay={onToggleMusicPlay}
        onOpenPlayer={onOpenMusicPlayer}
      />

      {/* Bottom Spaces Switcher + 16px Monochrome Brand Mark */}
      <div className="mt-2 flex items-center justify-between border-t border-black/[0.06] px-1 pt-2.5 dark:border-white/[0.07]">
        <div className="flex items-center gap-1.5">
          <BrandLogo
            logoId={config.logoId}
            paletteId={config.paletteId}
            variant="mono"
            size={15}
            className="text-neutral-500 dark:text-neutral-400"
          />
          <span className="text-[11px] font-medium text-neutral-500 dark:text-neutral-400">
            {SPACES.find((s) => s.id === activeSpace)?.label}
          </span>
        </div>

        <div className="flex items-center gap-1">
          <div className="flex items-center gap-1" role="group" aria-label="Browser Spaces">
            {SPACES.map((space) => {
              const isSelected = space.id === activeSpace;
              return (
                <button
                  key={space.id}
                  type="button"
                  onClick={() => onSelectSpace(space.id)}
                  aria-label={`Switch to ${space.label} space`}
                  title={`${space.label} Space`}
                  className={`flex h-5 w-5 items-center justify-center rounded-full transition-snappy ${
                    isSelected
                      ? 'bg-black/[0.08] dark:bg-white/[0.14]'
                      : 'hover:bg-black/[0.05] dark:hover:bg-white/[0.08]'
                  }`}
                >
                  <span
                    style={{
                      backgroundColor:
                        config.theme === 'dark' ? space.dotColorDark : space.dotColorLight,
                      opacity: isSelected ? 1 : 0.45,
                    }}
                    className="h-2 w-2 rounded-full transition-snappy"
                  />
                </button>
              );
            })}
          </div>
          <button
            type="button"
            onClick={onOpenSettings}
            aria-label="Open Settings"
            title="Settings (⌘,)"
            className="ml-0.5 flex h-6 w-6 items-center justify-center rounded-md text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <Settings size={13} />
          </button>
        </div>
      </div>
    </aside>
  );
};

export const CompactTopChrome: React.FC<SharedChromeProps> = ({
  tabs,
  activeTab,
  config,
  expanded,
  onMinimize,
  onToggleExpand,
  onSelectTab,
  onNewTab,
  onCloseTab,
  onTogglePin,
  onToggleMute,
  onReorderTabs,
  onNavigate,
  onGoBack,
  onGoForward,
  onOpenCommandBar,
  onOpenSettings,
  music,
  onOpenMusicPlayer,
  addressInputRef,
}) => {
  const [draggedId, setDraggedId] = useState<string | null>(null);
  const vibrancy = VIBRANCY_SPECS[config.vibrancyId];
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];
  const palette = PALETTE_SPECS[config.paletteId];
  const accentColor = config.theme === 'dark' ? palette.accentDark : palette.accentLight;
  const accentSoft = config.theme === 'dark' ? palette.accentSoftDark : palette.accentSoftLight;
  const canBack = activeTab.historyIndex > 0;
  const canForward = activeTab.historyIndex < activeTab.history.length - 1;

  return (
    <header
      style={{
        backgroundColor: config.theme === 'dark' ? vibrancy.darkChromeBg : vibrancy.lightChromeBg,
        backdropFilter: `blur(${vibrancy.blurPx}px)`,
      }}
      className="flex h-[42px] w-full shrink-0 items-center gap-2.5 border-b border-black/[0.08] px-3.5 dark:border-white/[0.08]"
    >
      <TrafficLights
        onMinimize={onMinimize}
        onToggleExpand={onToggleExpand}
        expanded={expanded}
      />

      <BrandLogo
        logoId={config.logoId}
        paletteId={config.paletteId}
        variant="mono"
        size={15}
        className="ml-1 shrink-0 text-neutral-600 dark:text-neutral-300"
      />

      <div className="flex shrink-0 items-center gap-0.5">
        <button
          type="button"
          onClick={onGoBack}
          disabled={!canBack}
          aria-label="Go back"
          className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 disabled:opacity-30 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
        >
          <ChevronLeft size={14} />
        </button>
        <button
          type="button"
          onClick={onGoForward}
          disabled={!canForward}
          aria-label="Go forward"
          className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 disabled:opacity-30 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
        >
          <ChevronRight size={14} />
        </button>
      </div>

      {/* Compact Inline URL Bar */}
      <InlineAddressBar
        activeTab={activeTab}
        config={config}
        compact
        onNavigate={onNavigate}
        onOpenCommandBar={onOpenCommandBar}
        inputRef={addressInputRef}
      />

      {/* Unified Horizontal Tabs Strip */}
      <div
        role="tablist"
        aria-label="Open tabs"
        className="flex min-w-0 flex-1 items-center gap-1 overflow-x-auto macos-scroll"
      >
        {tabs.map((tab) => {
          const isActive = tab.id === activeTab.id;
          return (
            <div
              key={tab.id}
              draggable
              onDragStart={() => setDraggedId(tab.id)}
              onDragOver={(e) => e.preventDefault()}
              onDrop={() => {
                if (draggedId) onReorderTabs(draggedId, tab.id);
                setDraggedId(null);
              }}
              onContextMenu={(e) => {
                e.preventDefault();
                onTogglePin(tab.id);
              }}
              style={{
                borderRadius: `${radius.innerPx}px`,
                backgroundColor: isActive ? accentSoft : undefined,
              }}
              className={`group flex h-[28px] shrink-0 items-center gap-1.5 border px-2 transition-snappy ${
                tab.pinned ? 'w-[34px] justify-center px-0' : 'max-w-[156px]'
              } ${
                isActive
                  ? 'border-black/[0.11] text-neutral-950 dark:border-white/[0.14] dark:text-white'
                  : 'border-transparent text-neutral-600 hover:bg-black/[0.045] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.06] dark:hover:text-neutral-200'
              }`}
            >
              <button
                type="button"
                role="tab"
                aria-selected={isActive}
                onClick={() => onSelectTab(tab.id)}
                title={tab.title}
                aria-label={tab.pinned ? `Pinned tab: ${tab.title}` : tab.title}
                className="flex min-w-0 flex-1 items-center justify-center gap-1.5 text-left"
              >
                <TabFavicon
                  faviconKey={tab.faviconKey}
                  logoId={config.logoId}
                  paletteId={config.paletteId}
                  size={13}
                />
                {!tab.pinned && <span className="truncate text-[11.5px] font-medium">{tab.title}</span>}
              </button>

              {!tab.pinned && tab.isPlayingAudio && (
                <AudioIndicator
                  isMuted={tab.isMuted}
                  tabTitle={tab.title}
                  accentColor={accentColor}
                  onToggleMute={(e) => {
                    e.stopPropagation();
                    onToggleMute(tab.id);
                  }}
                />
              )}

              {!tab.pinned && (
                <button
                  type="button"
                  onClick={(e) => {
                    e.stopPropagation();
                    onCloseTab(tab.id);
                  }}
                  aria-label={`Close ${tab.title}`}
                  className="flex h-4 w-4 shrink-0 items-center justify-center rounded text-neutral-400 opacity-0 transition-snappy hover:bg-black/10 hover:text-neutral-900 group-hover:opacity-100 dark:hover:bg-white/15 dark:hover:text-white"
                >
                  <X size={10.5} />
                </button>
              )}
            </div>
          );
        })}
      </div>

      <div className="flex shrink-0 items-center gap-0.5">
        <button
          type="button"
          onClick={onNewTab}
          aria-label="New Tab"
          title="New Tab (⌘T)"
          className="flex h-7 w-7 shrink-0 items-center justify-center rounded-md text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
        >
          <Plus size={15} />
        </button>
        <button
          type="button"
          onClick={onOpenMusicPlayer}
          aria-label="Open Music Player"
          title="Music Player (⌘M)"
          className="flex h-7 w-7 shrink-0 items-center justify-center rounded-md text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
        >
          {music.isPlaying && !music.isMuted ? (
            <span className="flex h-2.5 items-end gap-[1.5px]" aria-hidden="true">
              <span style={{ backgroundColor: accentColor }} className="audio-bar-1 h-2.5 w-[2px] origin-bottom rounded-full" />
              <span style={{ backgroundColor: accentColor }} className="audio-bar-2 h-2.5 w-[2px] origin-bottom rounded-full" />
              <span style={{ backgroundColor: accentColor }} className="audio-bar-3 h-2.5 w-[2px] origin-bottom rounded-full" />
            </span>
          ) : (
            <Music2 size={13.5} />
          )}
        </button>
        <button
          type="button"
          onClick={onOpenSettings}
          aria-label="Open Settings"
          title="Settings (⌘,)"
          className="flex h-7 w-7 shrink-0 items-center justify-center rounded-md text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
        >
          <Settings size={13.5} />
        </button>
      </div>
    </header>
  );
};

export const ClassicTopChrome: React.FC<SharedChromeProps> = ({
  tabs,
  activeTab,
  config,
  expanded,
  onMinimize,
  onToggleExpand,
  onSelectTab,
  onNewTab,
  onCloseTab,
  onTogglePin,
  onToggleMute,
  onReorderTabs,
  onNavigate,
  onGoBack,
  onGoForward,
  onReload,
  onOpenCommandBar,
  onOpenSettings,
  music,
  onOpenMusicPlayer,
  addressInputRef,
}) => {
  const [draggedId, setDraggedId] = useState<string | null>(null);
  const vibrancy = VIBRANCY_SPECS[config.vibrancyId];
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];
  const palette = PALETTE_SPECS[config.paletteId];
  const accentColor = config.theme === 'dark' ? palette.accentDark : palette.accentLight;
  const canBack = activeTab.historyIndex > 0;
  const canForward = activeTab.historyIndex < activeTab.history.length - 1;

  return (
    <header
      style={{
        backgroundColor: config.theme === 'dark' ? vibrancy.darkChromeBg : vibrancy.lightChromeBg,
        backdropFilter: `blur(${vibrancy.blurPx}px)`,
      }}
      className="flex w-full shrink-0 flex-col border-b border-black/[0.08] dark:border-white/[0.08]"
    >
      {/* Row 1: Classic Tab Strip */}
      <div className="flex h-[36px] items-center gap-2 px-3.5">
        <TrafficLights
          onMinimize={onMinimize}
          onToggleExpand={onToggleExpand}
          expanded={expanded}
        />

        <div
          role="tablist"
          aria-label="Open tabs"
          className="ml-1 flex min-w-0 flex-1 items-center gap-1 overflow-x-auto macos-scroll"
        >
          {tabs.map((tab) => {
            const isActive = tab.id === activeTab.id;
            return (
              <div
                key={tab.id}
                draggable
                onDragStart={() => setDraggedId(tab.id)}
                onDragOver={(e) => e.preventDefault()}
                onDrop={() => {
                  if (draggedId) onReorderTabs(draggedId, tab.id);
                  setDraggedId(null);
                }}
                onContextMenu={(e) => {
                  e.preventDefault();
                  onTogglePin(tab.id);
                }}
                style={{ borderRadius: `${radius.innerPx}px` }}
                className={`group flex h-[26px] shrink-0 items-center gap-1.5 border px-2.5 transition-snappy ${
                  tab.pinned ? 'w-[34px] justify-center px-0' : 'w-[162px]'
                } ${
                  isActive
                    ? 'border-black/[0.1] bg-white/85 text-neutral-950 shadow-xs dark:border-white/[0.14] dark:bg-white/[0.1] dark:text-white'
                    : 'border-transparent text-neutral-600 hover:bg-black/[0.045] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.05] dark:hover:text-neutral-200'
                }`}
              >
                <button
                  type="button"
                  role="tab"
                  aria-selected={isActive}
                  onClick={() => onSelectTab(tab.id)}
                  aria-label={tab.pinned ? `Pinned tab: ${tab.title}` : tab.title}
                  className="flex min-w-0 flex-1 items-center justify-center gap-1.5 text-left"
                >
                  <TabFavicon
                    faviconKey={tab.faviconKey}
                    logoId={config.logoId}
                    paletteId={config.paletteId}
                    size={13}
                  />
                  {!tab.pinned && <span className="truncate text-[11.5px] font-medium">{tab.title}</span>}
                </button>

                {!tab.pinned && tab.isPlayingAudio && (
                  <AudioIndicator
                    isMuted={tab.isMuted}
                    tabTitle={tab.title}
                    accentColor={accentColor}
                    onToggleMute={(e) => {
                      e.stopPropagation();
                      onToggleMute(tab.id);
                    }}
                  />
                )}

                {!tab.pinned && (
                  <button
                    type="button"
                    onClick={(e) => {
                      e.stopPropagation();
                      onCloseTab(tab.id);
                    }}
                    aria-label={`Close ${tab.title}`}
                    className="flex h-4 w-4 shrink-0 items-center justify-center rounded text-neutral-400 opacity-0 transition-snappy hover:bg-black/10 hover:text-neutral-900 group-hover:opacity-100 dark:hover:bg-white/15 dark:hover:text-white"
                  >
                    <X size={10.5} />
                  </button>
                )}
              </div>
            );
          })}
        </div>

        <button
          type="button"
          onClick={onNewTab}
          aria-label="New Tab"
          title="New Tab (⌘T)"
          className="flex h-6 w-6 shrink-0 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
        >
          <Plus size={14} />
        </button>
      </div>

      {/* Row 2: Slim Navigation + Centered Address Bar */}
      <div className="flex h-[38px] items-center justify-between gap-3 border-t border-black/[0.05] px-3.5 dark:border-white/[0.06]">
        <div className="flex items-center gap-1">
          <BrandLogo
            logoId={config.logoId}
            paletteId={config.paletteId}
            variant="mono"
            size={15}
            className="mr-1.5 text-neutral-600 dark:text-neutral-300"
          />
          <button
            type="button"
            onClick={onGoBack}
            disabled={!canBack}
            aria-label="Go back"
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 disabled:opacity-30 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <ChevronLeft size={14} />
          </button>
          <button
            type="button"
            onClick={onGoForward}
            disabled={!canForward}
            aria-label="Go forward"
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 disabled:opacity-30 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <ChevronRight size={14} />
          </button>
          <button
            type="button"
            onClick={onReload}
            aria-label="Reload page"
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <RotateCw size={12} />
          </button>
        </div>

        <div className="w-full max-w-[460px]">
          <InlineAddressBar
            activeTab={activeTab}
            config={config}
            onNavigate={onNavigate}
            onOpenCommandBar={onOpenCommandBar}
            inputRef={addressInputRef}
          />
        </div>

        <div className="flex w-[88px] items-center justify-end gap-1">
          <button
            type="button"
            onClick={() => onTogglePin(activeTab.id)}
            aria-label={activeTab.pinned ? 'Unpin active tab' : 'Pin active tab'}
            title={activeTab.pinned ? 'Unpin active tab' : 'Pin active tab'}
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            {activeTab.pinned ? <PinOff size={13} /> : <Pin size={13} />}
          </button>
          <button
            type="button"
            onClick={onOpenMusicPlayer}
            aria-label="Open Music Player"
            title="Music Player (⌘M)"
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            {music.isPlaying && !music.isMuted ? (
              <span className="flex h-2.5 items-end gap-[1.5px]" aria-hidden="true">
                <span style={{ backgroundColor: accentColor }} className="audio-bar-1 h-2.5 w-[2px] origin-bottom rounded-full" />
                <span style={{ backgroundColor: accentColor }} className="audio-bar-2 h-2.5 w-[2px] origin-bottom rounded-full" />
                <span style={{ backgroundColor: accentColor }} className="audio-bar-3 h-2.5 w-[2px] origin-bottom rounded-full" />
              </span>
            ) : (
              <Music2 size={13} />
            )}
          </button>
          <button
            type="button"
            onClick={onOpenSettings}
            aria-label="Open Settings"
            title="Settings (⌘,)"
            className="flex h-6 w-6 items-center justify-center rounded text-neutral-500 transition-snappy hover:bg-black/[0.06] hover:text-neutral-900 dark:text-neutral-400 dark:hover:bg-white/[0.08] dark:hover:text-white"
          >
            <Settings size={13} />
          </button>
        </div>
      </div>
    </header>
  );
};
