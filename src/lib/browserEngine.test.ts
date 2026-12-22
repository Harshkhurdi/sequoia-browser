import test from 'node:test';
import assert from 'node:assert/strict';
import {
  buildCommandResults,
  closeTabInList,
  createInitialTabs,
  createNewTab,
  DEFAULT_FAVORITES,
  goBackInTab,
  goForwardInTab,
  navigateTabInList,
  reorderTabsInList,
  resolveInputDestination,
  toggleMuteInList,
  togglePinInList,
} from './browserEngine';

test('resolveInputDestination routes known domains, arbitrary URLs, and searches cleanly', () => {
  assert.equal(resolveInputDestination('').pageKind, 'start');
  assert.equal(resolveInputDestination('developer.apple.com/documentation/webkit').pageKind, 'swift-docs');
  assert.equal(resolveInputDestination('github').pageKind, 'github-repo');
  assert.equal(resolveInputDestination('linear.app/sequoia-browser').pageKind, 'linear-app');
  assert.equal(resolveInputDestination('essays.craft.do/tactile-software').pageKind, 'essay-reader');
  assert.equal(resolveInputDestination('vimeo.com/design-systems/sequoia-motion').pageKind, 'video-film');

  const customUrl = resolveInputDestination('webkit.org');
  assert.equal(customUrl.pageKind, 'web-search');
  assert.equal(customUrl.url, 'https://webkit.org');

  const query = resolveInputDestination('swiftui vibrancy material');
  assert.equal(query.pageKind, 'web-search');
  assert.ok(query.url.includes('swiftui%20vibrancy%20material'));
});

test('closing active tab picks neighbor and closing last tab spawns a fresh Start Page', () => {
  const initial = createInitialTabs();
  const res1 = closeTabInList(initial, 'tab-linear', 'tab-linear', 'engineering');
  assert.equal(res1.tabs.length, initial.length - 1);
  assert.notEqual(res1.activeTabId, 'tab-linear');

  const single = [createNewTab('engineering', 'github', 'solo-1')];
  const resLast = closeTabInList(single, 'solo-1', 'solo-1', 'engineering');
  assert.equal(resLast.tabs.length, 1);
  assert.equal(resLast.tabs[0].pageKind, 'start');
  assert.equal(resLast.activeTabId, resLast.tabs[0].id);
});

test('pinning groups pinned tabs before unpinned tabs and reordering respects pin groups', () => {
  const initial = createInitialTabs();
  const pinnedLinear = togglePinInList(initial, 'tab-linear');
  const firstUnpinnedIdx = pinnedLinear.findIndex((t) => !t.pinned);
  const linearIdx = pinnedLinear.findIndex((t) => t.id === 'tab-linear');
  assert.ok(linearIdx < firstUnpinnedIdx, 'newly pinned tab should appear ahead of unpinned tabs');

  // Reorder two unpinned tabs
  const reordered = reorderTabsInList(initial, 'tab-linear', 'tab-start');
  const startIdx = reordered.findIndex((t) => t.id === 'tab-start');
  const movedLinearIdx = reordered.findIndex((t) => t.id === 'tab-linear');
  assert.ok(movedLinearIdx < startIdx, 'tab-linear should move ahead of tab-start');

  // Reordering across pinned/unpinned boundary is safely ignored
  const blocked = reorderTabsInList(initial, 'tab-linear', 'tab-swift');
  assert.deepEqual(
    blocked.map((t) => t.id),
    initial.map((t) => t.id)
  );
});

test('tab navigation updates history stack and supports back/forward', () => {
  let tabs = createInitialTabs();
  tabs = navigateTabInList(tabs, 'tab-start', 'github');
  tabs = navigateTabInList(tabs, 'tab-start', 'linear');

  let active = tabs.find((t) => t.id === 'tab-start')!;
  assert.equal(active.pageKind, 'linear-app');
  assert.equal(active.historyIndex, 2);

  tabs = goBackInTab(tabs, 'tab-start');
  active = tabs.find((t) => t.id === 'tab-start')!;
  assert.equal(active.pageKind, 'github-repo');
  assert.equal(active.historyIndex, 1);

  tabs = goForwardInTab(tabs, 'tab-start');
  active = tabs.find((t) => t.id === 'tab-start')!;
  assert.equal(active.pageKind, 'linear-app');
  assert.equal(active.historyIndex, 2);
});

test('audio mute toggle and fuzzy command search work deterministically', () => {
  const tabs = createInitialTabs();
  const muted = toggleMuteInList(tabs, 'tab-video');
  assert.equal(muted.find((t) => t.id === 'tab-video')?.isMuted, true);

  const results = buildCommandResults('wkweb', tabs, DEFAULT_FAVORITES);
  assert.ok(results.length >= 2);
  assert.equal(results[0].kind, 'navigate');
  assert.ok(results.some((r) => r.kind === 'open-tab' && r.tabId === 'tab-swift'));
});
