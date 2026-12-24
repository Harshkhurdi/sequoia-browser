/**
 * @license
 * SPDX-License-Identifier: Apache-2.0
 *
 * Modified by the Sequoia Browser project to integrate music playback,
 * the settings panel, and tab layout switching. See LICENSES/Apache-2.0.txt.
 */

import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { BrowserTab, CommandItem, DesignConfig, SpaceId, TabArchitecture } from './types/browser';
import {
  closeTabInList,
  createInitialTabs,
  createNewTab,
  DEFAULT_FAVORITES,
  goBackInTab,
  goForwardInTab,
  navigateTabInList,
  reorderTabsInList,
  setAudioPlayingInList,
  toggleMuteInList,
  togglePinInList,
} from './lib/browserEngine';
import { DEFAULT_DESIGN_CONFIG, toggleTabPosition, VIBRANCY_SPECS } from './lib/designSpec';
import {
  advancePlayback,
  clampProgress,
  getNextTrackIndex,
  getPrevTrackIndex,
  INITIAL_MUSIC_STATE,
  MUSIC_TRACKS,
  type MusicPlaybackState,
} from './lib/musicPlayer';
import { ambientAudioEngine } from './lib/audioSynth';
import { MacOSStage } from './components/MacOSStage';
import {
  ClassicTopChrome,
  CompactTopChrome,
  VerticalSidebarChrome,
} from './components/BrowserChrome';
import { StartPageView } from './components/StartPageView';
import { MockWebPages } from './components/MockWebPages';
import { CommandPalette } from './components/CommandPalette';
import { BrowserSettingsModal } from './components/BrowserSettingsModal';
import { MusicPlayerPopover } from './components/MusicPlayerPopover';
import { DesignLabPanel } from './components/DesignLabPanel';

const STORAGE_KEY = 'sequoia-browser-lab-config-v1';

function loadSavedConfig(): DesignConfig {
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (!raw) return DEFAULT_DESIGN_CONFIG;
    const parsed = JSON.parse(raw) as Partial<DesignConfig>;
    return { ...DEFAULT_DESIGN_CONFIG, ...parsed };
  } catch {
    return DEFAULT_DESIGN_CONFIG;
  }
}

export default function App() {
  const [config, setConfig] = useState<DesignConfig>(() => loadSavedConfig());
  const [tabs, setTabs] = useState<BrowserTab[]>(() => createInitialTabs());
  const [activeTabId, setActiveTabId] = useState<string>('tab-start');
  const [activeSpace, setActiveSpace] = useState<SpaceId>('engineering');
  const [commandOpen, setCommandOpen] = useState(false);
  const [commandNewTabMode, setCommandNewTabMode] = useState(false);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [musicOpen, setMusicOpen] = useState(false);
  const [music, setMusic] = useState<MusicPlaybackState>(INITIAL_MUSIC_STATE);
  const [windowExpanded, setWindowExpanded] = useState(false);
  const [windowMinimized, setWindowMinimized] = useState(false);
  const [reloading, setReloading] = useState(false);

  const addressInputRef = useRef<HTMLInputElement | null>(null);

  // Sync Tailwind v4 dark class on <html>
  useEffect(() => {
    const root = document.documentElement;
    if (config.theme === 'dark') {
      root.classList.add('dark');
    } else {
      root.classList.remove('dark');
    }
  }, [config.theme]);

  // Persist Design Lab preferences locally
  useEffect(() => {
    try {
      window.localStorage.setItem(STORAGE_KEY, JSON.stringify(config));
    } catch {
      // Ignore storage quota errors
    }
  }, [config]);

  // Sync Web Audio ambient engine with Music Player state
  useEffect(() => {
    const activeTrack = MUSIC_TRACKS[music.trackIndex] ?? MUSIC_TRACKS[0];
    ambientAudioEngine.sync(activeTrack, music.isPlaying, music.volume, music.isMuted);
  }, [music.trackIndex, music.isPlaying, music.volume, music.isMuted]);

  // Clean up audio engine on unmount
  useEffect(() => {
    return () => ambientAudioEngine.dispose();
  }, []);

  // Live 1-second track progress ticker while playing
  useEffect(() => {
    if (!music.isPlaying) return;
    const timer = window.setInterval(() => {
      setMusic((prev) => advancePlayback(prev, MUSIC_TRACKS, 1));
    }, 1000);
    return () => window.clearInterval(timer);
  }, [music.isPlaying]);

  const activeTab = useMemo(
    () => tabs.find((t) => t.id === activeTabId) ?? tabs[0],
    [tabs, activeTabId]
  );

  const updateConfig = useCallback((patch: Partial<DesignConfig>) => {
    setConfig((prev) => ({ ...prev, ...patch }));
  }, []);

  const openFreshStartTab = useCallback(() => {
    const fresh = createNewTab(activeSpace, '');
    setTabs((prev) => [...prev, fresh]);
    setActiveTabId(fresh.id);
    setWindowMinimized(false);
  }, [activeSpace]);

  const handleNewTabTrigger = useCallback(() => {
    setWindowMinimized(false);
    if (config.newTabMode === 'command-bar') {
      setCommandNewTabMode(true);
      setCommandOpen(true);
      return;
    }
    openFreshStartTab();
  }, [config.newTabMode, openFreshStartTab]);

  const handleCloseTab = useCallback(
    (tabId: string) => {
      setTabs((prev) => {
        const result = closeTabInList(prev, activeTabId, tabId, activeSpace);
        setActiveTabId(result.activeTabId);
        return result.tabs;
      });
    },
    [activeTabId, activeSpace]
  );

  const handleNavigate = useCallback(
    (input: string, inNewTab = false) => {
      if (inNewTab) {
        const fresh = createNewTab(activeSpace, input);
        setTabs((prev) => [...prev, fresh]);
        setActiveTabId(fresh.id);
        return;
      }
      setTabs((prev) => navigateTabInList(prev, activeTab.id, input));
    },
    [activeSpace, activeTab.id]
  );

  const handleReload = useCallback(() => {
    setReloading(true);
    window.setTimeout(() => setReloading(false), 180);
  }, []);

  const handleSelectSpace = useCallback(
    (spaceId: SpaceId) => {
      setActiveSpace(spaceId);
      const matching = tabs.find((t) => !t.pinned && t.spaceId === spaceId);
      if (matching) {
        setActiveTabId(matching.id);
      } else {
        const fresh = createNewTab(spaceId, '');
        setTabs((prev) => [...prev, fresh]);
        setActiveTabId(fresh.id);
      }
    },
    [tabs]
  );

  const handleCommandAction = useCallback(
    (actionId: NonNullable<CommandItem['actionId']>) => {
      switch (actionId) {
        case 'new-tab':
          openFreshStartTab();
          break;
        case 'toggle-theme':
          setConfig((prev) => ({ ...prev, theme: prev.theme === 'dark' ? 'light' : 'dark' }));
          break;
        case 'toggle-sidebar':
          setConfig((prev) => ({
            ...prev,
            tabArchitecture: 'vertical-sidebar',
            sidebarCollapsed: !prev.sidebarCollapsed,
          }));
          break;
        case 'switch-layout': {
          const order: TabArchitecture[] = ['vertical-sidebar', 'compact-top', 'classic-top'];
          setConfig((prev) => {
            const idx = order.indexOf(prev.tabArchitecture);
            return { ...prev, tabArchitecture: order[(idx + 1) % order.length] };
          });
          break;
        }
      }
    },
    [openFreshStartTab]
  );

  // Global keyboard shortcuts (Cmd/Ctrl+K, T, W, B, L)
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const mod = e.metaKey || e.ctrlKey;
      if (!mod) return;
      const key = e.key.toLowerCase();

      if (key === 'k') {
        e.preventDefault();
        setCommandNewTabMode(false);
        setCommandOpen((o) => !o);
      } else if (key === 't') {
        e.preventDefault();
        handleNewTabTrigger();
      } else if (key === 'w') {
        e.preventDefault();
        handleCloseTab(activeTab.id);
      } else if (key === 'b') {
        e.preventDefault();
        setConfig((prev) => ({
          ...prev,
          sidebarCollapsed: !prev.sidebarCollapsed,
        }));
      } else if (key === 'l') {
        e.preventDefault();
        addressInputRef.current?.focus();
      } else if (key === ',') {
        e.preventDefault();
        setCommandOpen(false);
        setMusicOpen(false);
        setSettingsOpen((o) => !o);
      } else if (key === 'm') {
        e.preventDefault();
        setCommandOpen(false);
        setSettingsOpen(false);
        setMusicOpen((o) => !o);
      }
    };

    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [activeTab.id, handleCloseTab, handleNewTabTrigger]);

  const vibrancy = VIBRANCY_SPECS[config.vibrancyId];
  const isVertical = config.tabArchitecture === 'vertical-sidebar';

  const chromeProps = {
    tabs,
    activeTab,
    activeSpace,
    config,
    expanded: windowExpanded,
    onMinimize: () => setWindowMinimized(true),
    onToggleExpand: () => setWindowExpanded((e) => !e),
    onSelectTab: (id: string) => setActiveTabId(id),
    onNewTab: handleNewTabTrigger,
    onCloseTab: handleCloseTab,
    onTogglePin: (id: string) => setTabs((prev) => togglePinInList(prev, id)),
    onToggleMute: (id: string) => setTabs((prev) => toggleMuteInList(prev, id)),
    onReorderTabs: (src: string, dst: string) =>
      setTabs((prev) => reorderTabsInList(prev, src, dst)),
    onNavigate: (input: string) => handleNavigate(input, false),
    onGoBack: () => setTabs((prev) => goBackInTab(prev, activeTab.id)),
    onGoForward: () => setTabs((prev) => goForwardInTab(prev, activeTab.id)),
    onReload: handleReload,
    onToggleSidebar: () => updateConfig({ sidebarCollapsed: !config.sidebarCollapsed }),
    onSelectSpace: handleSelectSpace,
    onOpenCommandBar: () => {
      setSettingsOpen(false);
      setMusicOpen(false);
      setCommandNewTabMode(false);
      setCommandOpen(true);
    },
    onOpenSettings: () => {
      setCommandOpen(false);
      setMusicOpen(false);
      setSettingsOpen(true);
    },
    music,
    onToggleMusicPlay: () =>
      setMusic((prev) => ({ ...prev, isPlaying: !prev.isPlaying })),
    onOpenMusicPlayer: () => {
      setCommandOpen(false);
      setSettingsOpen(false);
      setMusicOpen(true);
    },
    addressInputRef,
  };

  return (
    <MacOSStage
      config={config}
      windowMinimized={windowMinimized}
      onToggleTheme={() => updateConfig({ theme: config.theme === 'dark' ? 'light' : 'dark' })}
      onRestoreOrToggleWindow={() => setWindowMinimized((m) => !m)}
      onNewTab={handleNewTabTrigger}
      onOpenCommandBar={() => {
        setSettingsOpen(false);
        setMusicOpen(false);
        setCommandNewTabMode(false);
        setCommandOpen(true);
      }}
      onOpenSettings={() => {
        setWindowMinimized(false);
        setCommandOpen(false);
        setMusicOpen(false);
        setSettingsOpen(true);
      }}
      onOpenMusicPlayer={() => {
        setWindowMinimized(false);
        setCommandOpen(false);
        setSettingsOpen(false);
        setMusicOpen(true);
      }}
    >
      {/* Centered macOS Browser Window */}
      {windowMinimized ? (
        <div className="flex flex-col items-center gap-3 text-center">
          <p className="rounded-full border border-black/10 bg-white/70 px-4 py-2 text-[12.5px] font-medium text-neutral-800 backdrop-blur-xl dark:border-white/15 dark:bg-black/45 dark:text-neutral-200">
            Browser window minimized to Dock
          </p>
          <button
            type="button"
            onClick={() => setWindowMinimized(false)}
            className="rounded-lg bg-neutral-900 px-4 py-2 text-[12.5px] font-medium text-white shadow-md transition-snappy hover:bg-neutral-800 dark:bg-white dark:text-neutral-950 dark:hover:bg-neutral-200"
          >
            Restore Browser Window
          </button>
        </div>
      ) : (
        <div
          data-testid="browser-window"
          data-architecture={config.tabArchitecture}
          data-theme={config.theme}
          className={`relative flex overflow-hidden rounded-[12px] border border-black/[0.14] shadow-[0_28px_80px_rgba(0,0,0,0.3),0_0_0_0.5px_rgba(255,255,255,0.45)_inset] transition-snappy dark:border-white/[0.13] dark:shadow-[0_32px_90px_rgba(0,0,0,0.68),0_0_0_0.5px_rgba(255,255,255,0.14)_inset] ${
            windowExpanded
              ? 'h-[calc(100vh-112px)] w-full max-w-[1380px]'
              : 'h-[min(740px,calc(100vh-124px))] w-full max-w-[1140px]'
          } ${isVertical && !config.sidebarCollapsed ? 'flex-row' : 'flex-col'}`}
        >
          {/* Active Tab Architecture Chrome */}
          {config.tabArchitecture === 'vertical-sidebar' && (
            <VerticalSidebarChrome {...chromeProps} />
          )}
          {config.tabArchitecture === 'compact-top' && <CompactTopChrome {...chromeProps} />}
          {config.tabArchitecture === 'classic-top' && <ClassicTopChrome {...chromeProps} />}

          {/* Active WebKit Viewport Surface */}
          <div
            style={
              activeTab.pageKind === 'start'
                ? {
                    backgroundColor:
                      config.theme === 'dark' ? vibrancy.darkSurfaceBg : vibrancy.lightSurfaceBg,
                    backdropFilter: `blur(${vibrancy.blurPx}px)`,
                  }
                : undefined
            }
            className={`relative flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden transition-opacity duration-150 ${
              reloading ? 'opacity-60' : 'opacity-100'
            } ${
              activeTab.pageKind === 'start'
                ? ''
                : 'bg-white dark:bg-[#111216]'
            }`}
          >
            {activeTab.pageKind === 'start' ? (
              <StartPageView
                config={config}
                favorites={DEFAULT_FAVORITES}
                onNavigate={(input) => handleNavigate(input, false)}
                onOpenCommandBar={() => {
                  setCommandNewTabMode(false);
                  setCommandOpen(true);
                }}
              />
            ) : (
              <MockWebPages
                tab={activeTab}
                config={config}
                onNavigate={(input) => handleNavigate(input, false)}
                onTogglePlaying={(playing) =>
                  setTabs((prev) => setAudioPlayingInList(prev, activeTab.id, playing))
                }
                onToggleMute={() => setTabs((prev) => toggleMuteInList(prev, activeTab.id))}
              />
            )}
          </div>

          {/* Floating Spotlight / Raycast Command Bar inside the Browser Window */}
          <CommandPalette
            open={commandOpen}
            openInNewTab={commandNewTabMode}
            tabs={tabs}
            favorites={DEFAULT_FAVORITES}
            config={config}
            onClose={() => setCommandOpen(false)}
            onSelectTab={(id) => setActiveTabId(id)}
            onNavigate={handleNavigate}
            onAction={handleCommandAction}
          />

          {/* Browser Settings Sheet (including Side <-> Top Tab Position toggle) */}
          <BrowserSettingsModal
            open={settingsOpen}
            config={config}
            onClose={() => setSettingsOpen(false)}
            onToggleTabPosition={() => setConfig((prev) => toggleTabPosition(prev))}
            onUpdate={updateConfig}
          />

          {/* Integrated Frosted-Glass Music Player Popover */}
          <MusicPlayerPopover
            open={musicOpen}
            music={music}
            config={config}
            onClose={() => setMusicOpen(false)}
            onTogglePlay={() =>
              setMusic((prev) => ({ ...prev, isPlaying: !prev.isPlaying }))
            }
            onNext={() =>
              setMusic((prev) => ({
                ...prev,
                trackIndex: getNextTrackIndex(prev.trackIndex, MUSIC_TRACKS.length),
                currentTimeSec: 0,
              }))
            }
            onPrev={() =>
              setMusic((prev) => ({
                ...prev,
                trackIndex: getPrevTrackIndex(prev.trackIndex, MUSIC_TRACKS.length),
                currentTimeSec: 0,
              }))
            }
            onSeek={(sec) =>
              setMusic((prev) => {
                const track = MUSIC_TRACKS[prev.trackIndex] ?? MUSIC_TRACKS[0];
                return { ...prev, currentTimeSec: clampProgress(sec, track.durationSec) };
              })
            }
            onVolumeChange={(vol) =>
              setMusic((prev) => ({ ...prev, volume: vol, isMuted: vol === 0 }))
            }
            onToggleMute={() =>
              setMusic((prev) => ({ ...prev, isMuted: !prev.isMuted }))
            }
            onSelectTrack={(index) =>
              setMusic((prev) => ({
                ...prev,
                trackIndex: index,
                currentTimeSec: 0,
                isPlaying: true,
              }))
            }
          />
        </div>
      )}

      {/* Floating Collapsible Design Lab Control Pill & Inspector */}
      <DesignLabPanel config={config} onUpdate={updateConfig} />
    </MacOSStage>
  );
}
