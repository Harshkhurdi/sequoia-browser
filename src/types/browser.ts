export type ThemeMode = 'dark' | 'light';

export type TabArchitecture = 'vertical-sidebar' | 'compact-top' | 'classic-top';

export type NewTabMode = 'start-page' | 'command-bar';

export type LogoId = 'prism-slash' | 'kinetic-arc' | 'velo-monolith' | 'pure-aperture';

export type PaletteId = 'monochrome' | 'macos-blue' | 'obsidian-cyan' | 'warm-titanium' | 'emerald';

export type VibrancyId = 'ultra-thin' | 'thin' | 'solid-minimal';

export type CornerRadiusId = 'crisp' | 'native' | 'soft';

export type SpaceId = 'engineering' | 'design' | 'reading';

export type MockPageKind =
  | 'start'
  | 'swift-docs'
  | 'github-repo'
  | 'essay-reader'
  | 'linear-app'
  | 'video-film'
  | 'web-search';

export interface HistoryEntry {
  url: string;
  title: string;
  pageKind: MockPageKind;
  query?: string;
}

export interface BrowserTab {
  id: string;
  title: string;
  url: string;
  pageKind: MockPageKind;
  query?: string;
  faviconKey: 'start' | 'swift' | 'github' | 'essay' | 'linear' | 'video' | 'search';
  pinned: boolean;
  isPlayingAudio: boolean;
  isMuted: boolean;
  spaceId: SpaceId;
  history: HistoryEntry[];
  historyIndex: number;
}

export interface FavoriteTile {
  id: string;
  title: string;
  domain: string;
  url: string;
  pageKind: MockPageKind;
  faviconKey: BrowserTab['faviconKey'];
  monogram: string;
}

export interface SpaceDefinition {
  id: SpaceId;
  label: string;
  dotColorDark: string;
  dotColorLight: string;
}

export interface DesignConfig {
  theme: ThemeMode;
  tabArchitecture: TabArchitecture;
  preferredTopLayout: 'compact-top' | 'classic-top';
  newTabMode: NewTabMode;
  logoId: LogoId;
  paletteId: PaletteId;
  vibrancyId: VibrancyId;
  cornerRadiusId: CornerRadiusId;
  sidebarCollapsed: boolean;
  showStartClock: boolean;
}

export interface CommandItem {
  id: string;
  kind: 'open-tab' | 'favorite' | 'navigate' | 'action';
  title: string;
  subtitle: string;
  url?: string;
  tabId?: string;
  actionId?: 'toggle-theme' | 'toggle-sidebar' | 'new-tab' | 'switch-layout';
  faviconKey?: BrowserTab['faviconKey'];
  score: number;
}
