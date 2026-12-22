import type {
  BrowserTab,
  CommandItem,
  FavoriteTile,
  HistoryEntry,
  MockPageKind,
  SpaceDefinition,
  SpaceId,
} from '../types/browser';

export const SPACES: SpaceDefinition[] = [
  { id: 'engineering', label: 'Engineering', dotColorDark: '#60A5FA', dotColorLight: '#2563EB' },
  { id: 'design', label: 'Design', dotColorDark: '#A78BFA', dotColorLight: '#7C3AED' },
  { id: 'reading', label: 'Reading', dotColorDark: '#34D399', dotColorLight: '#059669' },
];

export const DEFAULT_FAVORITES: FavoriteTile[] = [
  {
    id: 'fav-swift',
    title: 'Swift Docs',
    domain: 'developer.apple.com',
    url: 'https://developer.apple.com/documentation/webkit/wkwebview',
    pageKind: 'swift-docs',
    faviconKey: 'swift',
    monogram: 'Sw',
  },
  {
    id: 'fav-github',
    title: 'GitHub',
    domain: 'github.com',
    url: 'https://github.com/velo-browser/sequoia-webkit',
    pageKind: 'github-repo',
    faviconKey: 'github',
    monogram: 'Gh',
  },
  {
    id: 'fav-linear',
    title: 'Linear',
    domain: 'linear.app',
    url: 'https://linear.app/sequoia-browser/cycle/14',
    pageKind: 'linear-app',
    faviconKey: 'linear',
    monogram: 'Ln',
  },
  {
    id: 'fav-essay',
    title: 'Essays',
    domain: 'essays.craft.do',
    url: 'https://essays.craft.do/tactile-software',
    pageKind: 'essay-reader',
    faviconKey: 'essay',
    monogram: 'Es',
  },
  {
    id: 'fav-vimeo',
    title: 'Motion Reel',
    domain: 'vimeo.com',
    url: 'https://vimeo.com/design-systems/sequoia-motion',
    pageKind: 'video-film',
    faviconKey: 'video',
    monogram: 'Vm',
  },
  {
    id: 'fav-webkit',
    title: 'WebKit',
    domain: 'webkit.org',
    url: 'https://webkit.org/blog/sequoia-swiftui-interoperability',
    pageKind: 'web-search',
    faviconKey: 'search',
    monogram: 'Wk',
  },
];

export interface ResolvedDestination {
  url: string;
  title: string;
  pageKind: MockPageKind;
  faviconKey: BrowserTab['faviconKey'];
  query?: string;
}

export function resolveInputDestination(rawInput: string): ResolvedDestination {
  const trimmed = rawInput.trim();
  if (!trimmed || trimmed === 'about:blank' || trimmed === 'sequoia://start') {
    return {
      url: '',
      title: 'Start Page',
      pageKind: 'start',
      faviconKey: 'start',
    };
  }

  const lower = trimmed.toLowerCase();

  if (
    lower.includes('developer.apple.com') ||
    lower.includes('wkwebview') ||
    lower === 'swift' ||
    lower === 'swift docs' ||
    lower.includes('swiftui docs')
  ) {
    return {
      url: 'https://developer.apple.com/documentation/webkit/wkwebview',
      title: 'WKWebView — Apple Developer',
      pageKind: 'swift-docs',
      faviconKey: 'swift',
    };
  }

  if (
    lower.includes('github.com') ||
    lower === 'github' ||
    lower.includes('sequoia-webkit') ||
    lower.includes('velo-browser')
  ) {
    return {
      url: 'https://github.com/velo-browser/sequoia-webkit',
      title: 'velo-browser/sequoia-webkit',
      pageKind: 'github-repo',
      faviconKey: 'github',
    };
  }

  if (
    lower.includes('linear.app') ||
    lower === 'linear' ||
    lower.includes('cycle/14') ||
    lower.includes('issues')
  ) {
    return {
      url: 'https://linear.app/sequoia-browser/cycle/14',
      title: 'Cycle 14 — Linear',
      pageKind: 'linear-app',
      faviconKey: 'linear',
    };
  }

  if (
    lower.includes('essays.craft.do') ||
    lower.includes('tactile-software') ||
    lower === 'essays' ||
    lower === 'essay' ||
    lower.includes('reader')
  ) {
    return {
      url: 'https://essays.craft.do/tactile-software',
      title: 'On Tactile Software',
      pageKind: 'essay-reader',
      faviconKey: 'essay',
    };
  }

  if (
    lower.includes('vimeo.com') ||
    lower.includes('sequoia-motion') ||
    lower === 'vimeo' ||
    lower.includes('video') ||
    lower.includes('motion')
  ) {
    return {
      url: 'https://vimeo.com/design-systems/sequoia-motion',
      title: 'Sequoia Motion Study — Vimeo',
      pageKind: 'video-film',
      faviconKey: 'video',
    };
  }

  // Check if it looks like a URL with domain
  const looksLikeUrl =
    /^https?:\/\//i.test(trimmed) ||
    (/^[a-z0-9-]+(\.[a-z]{2,})(\/\S*)?$/i.test(trimmed) && !trimmed.includes(' '));

  if (looksLikeUrl) {
    const normalizedUrl = /^https?:\/\//i.test(trimmed) ? trimmed : `https://${trimmed}`;
    let hostLabel = trimmed.replace(/^https?:\/\//i, '').split('/')[0];
    if (hostLabel.startsWith('www.')) {
      hostLabel = hostLabel.slice(4);
    }
    return {
      url: normalizedUrl,
      title: hostLabel,
      pageKind: 'web-search',
      faviconKey: 'search',
      query: hostLabel,
    };
  }

  return {
    url: `https://kagi.com/search?q=${encodeURIComponent(trimmed)}`,
    title: `${trimmed} — Search`,
    pageKind: 'web-search',
    faviconKey: 'search',
    query: trimmed,
  };
}

export function formatDisplayUrl(url: string): string {
  if (!url) return '';
  return url
    .replace(/^https?:\/\//i, '')
    .replace(/^www\./i, '')
    .replace(/\/$/, '');
}

export function extractDomain(url: string): string {
  if (!url) return 'Start Page';
  const cleaned = formatDisplayUrl(url);
  return cleaned.split('/')[0] || cleaned;
}

function makeHistoryEntry(dest: ResolvedDestination): HistoryEntry {
  return {
    url: dest.url,
    title: dest.title,
    pageKind: dest.pageKind,
    query: dest.query,
  };
}

export function createInitialTabs(): BrowserTab[] {
  const startDest = resolveInputDestination('');
  const swiftDest = resolveInputDestination('https://developer.apple.com/documentation/webkit/wkwebview');
  const githubDest = resolveInputDestination('https://github.com/velo-browser/sequoia-webkit');
  const linearDest = resolveInputDestination('https://linear.app/sequoia-browser/cycle/14');
  const essayDest = resolveInputDestination('https://essays.craft.do/tactile-software');
  const videoDest = resolveInputDestination('https://vimeo.com/design-systems/sequoia-motion');

  return [
    {
      id: 'tab-swift',
      ...swiftDest,
      pinned: true,
      isPlayingAudio: false,
      isMuted: false,
      spaceId: 'engineering',
      history: [makeHistoryEntry(swiftDest)],
      historyIndex: 0,
    },
    {
      id: 'tab-github',
      ...githubDest,
      pinned: true,
      isPlayingAudio: false,
      isMuted: false,
      spaceId: 'engineering',
      history: [makeHistoryEntry(githubDest)],
      historyIndex: 0,
    },
    {
      id: 'tab-start',
      ...startDest,
      pinned: false,
      isPlayingAudio: false,
      isMuted: false,
      spaceId: 'engineering',
      history: [makeHistoryEntry(startDest)],
      historyIndex: 0,
    },
    {
      id: 'tab-linear',
      ...linearDest,
      pinned: false,
      isPlayingAudio: false,
      isMuted: false,
      spaceId: 'engineering',
      history: [makeHistoryEntry(linearDest)],
      historyIndex: 0,
    },
    {
      id: 'tab-essay',
      ...essayDest,
      pinned: false,
      isPlayingAudio: false,
      isMuted: false,
      spaceId: 'engineering',
      history: [makeHistoryEntry(essayDest)],
      historyIndex: 0,
    },
    {
      id: 'tab-video',
      ...videoDest,
      pinned: false,
      isPlayingAudio: true,
      isMuted: false,
      spaceId: 'engineering',
      history: [makeHistoryEntry(videoDest)],
      historyIndex: 0,
    },
  ];
}

export function createNewTab(
  spaceId: SpaceId,
  destinationInput = '',
  idOverride?: string
): BrowserTab {
  const dest = resolveInputDestination(destinationInput);
  return {
    id: idOverride ?? `tab-${Date.now()}-${Math.random().toString(36).slice(2, 6)}`,
    ...dest,
    pinned: false,
    isPlayingAudio: dest.pageKind === 'video-film',
    isMuted: false,
    spaceId,
    history: [makeHistoryEntry(dest)],
    historyIndex: 0,
  };
}

export function closeTabInList(
  tabs: BrowserTab[],
  activeTabId: string,
  targetTabId: string,
  fallbackSpace: SpaceId
): { tabs: BrowserTab[]; activeTabId: string } {
  const idx = tabs.findIndex((t) => t.id === targetTabId);
  if (idx === -1) {
    return { tabs, activeTabId };
  }

  const remaining = tabs.filter((t) => t.id !== targetTabId);
  if (remaining.length === 0) {
    const fresh = createNewTab(fallbackSpace, '');
    return { tabs: [fresh], activeTabId: fresh.id };
  }

  if (activeTabId !== targetTabId) {
    return { tabs: remaining, activeTabId };
  }

  const nextIndex = Math.min(idx, remaining.length - 1);
  return {
    tabs: remaining,
    activeTabId: remaining[nextIndex].id,
  };
}

export function togglePinInList(tabs: BrowserTab[], targetTabId: string): BrowserTab[] {
  const target = tabs.find((t) => t.id === targetTabId);
  if (!target) return tabs;

  const updated = tabs.map((t) =>
    t.id === targetTabId ? { ...t, pinned: !t.pinned } : t
  );

  // Keep pinned tabs ordered ahead of unpinned tabs while preserving relative order
  const pinned = updated.filter((t) => t.pinned);
  const unpinned = updated.filter((t) => !t.pinned);
  return [...pinned, ...unpinned];
}

export function toggleMuteInList(tabs: BrowserTab[], targetTabId: string): BrowserTab[] {
  return tabs.map((t) =>
    t.id === targetTabId ? { ...t, isMuted: !t.isMuted } : t
  );
}

export function setAudioPlayingInList(
  tabs: BrowserTab[],
  targetTabId: string,
  playing: boolean
): BrowserTab[] {
  return tabs.map((t) =>
    t.id === targetTabId ? { ...t, isPlayingAudio: playing, isMuted: playing ? false : t.isMuted } : t
  );
}

export function reorderTabsInList(
  tabs: BrowserTab[],
  sourceTabId: string,
  targetTabId: string
): BrowserTab[] {
  if (sourceTabId === targetTabId) return tabs;
  const sourceIdx = tabs.findIndex((t) => t.id === sourceTabId);
  const targetIdx = tabs.findIndex((t) => t.id === targetTabId);
  if (sourceIdx === -1 || targetIdx === -1) return tabs;

  // Only allow reordering within the same pin group so pinned and unpinned remain cleanly separated
  if (tabs[sourceIdx].pinned !== tabs[targetIdx].pinned) {
    return tabs;
  }

  const next = [...tabs];
  const [moved] = next.splice(sourceIdx, 1);
  next.splice(targetIdx, 0, moved);
  return next;
}

export function navigateTabInList(
  tabs: BrowserTab[],
  tabId: string,
  rawInput: string
): BrowserTab[] {
  const dest = resolveInputDestination(rawInput);
  return tabs.map((tab) => {
    if (tab.id !== tabId) return tab;
    const truncatedHistory = tab.history.slice(0, tab.historyIndex + 1);
    const nextEntry = makeHistoryEntry(dest);
    const nextHistory = [...truncatedHistory, nextEntry];
    return {
      ...tab,
      ...dest,
      isPlayingAudio: dest.pageKind === 'video-film' ? true : tab.isPlayingAudio && dest.pageKind === tab.pageKind,
      history: nextHistory,
      historyIndex: nextHistory.length - 1,
    };
  });
}

export function goBackInTab(tabs: BrowserTab[], tabId: string): BrowserTab[] {
  return tabs.map((tab) => {
    if (tab.id !== tabId || tab.historyIndex <= 0) return tab;
    const nextIndex = tab.historyIndex - 1;
    const entry = tab.history[nextIndex];
    const dest = resolveInputDestination(entry.url || '');
    return {
      ...tab,
      url: entry.url,
      title: entry.title,
      pageKind: entry.pageKind,
      query: entry.query,
      faviconKey: dest.faviconKey,
      historyIndex: nextIndex,
    };
  });
}

export function goForwardInTab(tabs: BrowserTab[], tabId: string): BrowserTab[] {
  return tabs.map((tab) => {
    if (tab.id !== tabId || tab.historyIndex >= tab.history.length - 1) return tab;
    const nextIndex = tab.historyIndex + 1;
    const entry = tab.history[nextIndex];
    const dest = resolveInputDestination(entry.url || '');
    return {
      ...tab,
      url: entry.url,
      title: entry.title,
      pageKind: entry.pageKind,
      query: entry.query,
      faviconKey: dest.faviconKey,
      historyIndex: nextIndex,
    };
  });
}

export function fuzzyScore(query: string, target: string): number {
  const q = query.trim().toLowerCase();
  const t = target.toLowerCase();
  if (!q) return 1;
  if (t === q) return 100;
  if (t.startsWith(q)) return 85;
  if (t.includes(q)) return 65;

  let qi = 0;
  let consecutive = 0;
  let score = 0;
  for (let ti = 0; ti < t.length && qi < q.length; ti++) {
    if (t[ti] === q[qi]) {
      qi++;
      consecutive++;
      score += 8 + consecutive * 4;
    } else {
      consecutive = 0;
    }
  }
  return qi === q.length ? score : 0;
}

export function buildCommandResults(
  query: string,
  tabs: BrowserTab[],
  favorites: FavoriteTile[]
): CommandItem[] {
  const trimmed = query.trim();
  const items: CommandItem[] = [];

  if (trimmed) {
    const dest = resolveInputDestination(trimmed);
    const isUrlOrDirect = dest.pageKind !== 'web-search' || /^https?:\/\//i.test(trimmed) || trimmed.includes('.');
    items.push({
      id: 'cmd-direct-nav',
      kind: 'navigate',
      title: isUrlOrDirect ? `Open ${dest.title}` : `Search web for "${trimmed}"`,
      subtitle: dest.url || trimmed,
      url: trimmed,
      faviconKey: dest.faviconKey,
      score: 120,
    });
  }

  for (const tab of tabs) {
    const titleScore = fuzzyScore(trimmed, tab.title);
    const urlScore = fuzzyScore(trimmed, tab.url);
    const best = Math.max(titleScore, urlScore);
    if (!trimmed || best > 0) {
      items.push({
        id: `cmd-tab-${tab.id}`,
        kind: 'open-tab',
        title: tab.title,
        subtitle: tab.url ? formatDisplayUrl(tab.url) : 'Start Page',
        tabId: tab.id,
        faviconKey: tab.faviconKey,
        score: trimmed ? best + 15 : 50,
      });
    }
  }

  for (const fav of favorites) {
    const best = Math.max(fuzzyScore(trimmed, fav.title), fuzzyScore(trimmed, fav.domain));
    if (!trimmed || best > 0) {
      const alreadyOpen = tabs.some((t) => t.url === fav.url);
      if (!alreadyOpen) {
        items.push({
          id: `cmd-fav-${fav.id}`,
          kind: 'favorite',
          title: fav.title,
          subtitle: fav.domain,
          url: fav.url,
          faviconKey: fav.faviconKey,
          score: trimmed ? best : 30,
        });
      }
    }
  }

  const actions: Array<{
    id: string;
    actionId: CommandItem['actionId'];
    title: string;
    subtitle: string;
  }> = [
    {
      id: 'cmd-action-new-tab',
      actionId: 'new-tab',
      title: 'New Tab',
      subtitle: 'Open a clean Start Page tab',
    },
    {
      id: 'cmd-action-theme',
      actionId: 'toggle-theme',
      title: 'Toggle Appearance',
      subtitle: 'Switch between Light Mode and Dark Mode',
    },
    {
      id: 'cmd-action-sidebar',
      actionId: 'toggle-sidebar',
      title: 'Toggle Sidebar',
      subtitle: 'Collapse or expand the frosted sidebar (⌘B)',
    },
    {
      id: 'cmd-action-layout',
      actionId: 'switch-layout',
      title: 'Cycle Tab Architecture',
      subtitle: 'Compare Vertical Sidebar, Compact Top, and Classic Tabs',
    },
  ];

  for (const act of actions) {
    const score = Math.max(fuzzyScore(trimmed, act.title), fuzzyScore(trimmed, act.subtitle));
    if (!trimmed || score > 0) {
      items.push({
        id: act.id,
        kind: 'action',
        title: act.title,
        subtitle: act.subtitle,
        actionId: act.actionId,
        score: trimmed ? score - 5 : 10,
      });
    }
  }

  return items.sort((a, b) => b.score - a.score).slice(0, 9);
}
