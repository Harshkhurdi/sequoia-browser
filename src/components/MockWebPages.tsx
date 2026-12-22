import React, { useState } from 'react';
import {
  Check,
  CheckCircle2,
  Circle,
  Copy,
  FileCode2,
  Folder,
  GitBranch,
  Pause,
  Play,
  Star,
  Volume2,
  VolumeX,
} from 'lucide-react';
import type { BrowserTab, DesignConfig } from '../types/browser';
import { CORNER_RADIUS_SPECS, PALETTE_SPECS } from '../lib/designSpec';

const DESIGN_FILM_IMG = '/src/assets/images/design_film_frame_1797697655695.jpg';

interface MockWebPagesProps {
  tab: BrowserTab;
  config: DesignConfig;
  onNavigate: (url: string) => void;
  onTogglePlaying: (playing: boolean) => void;
  onToggleMute: () => void;
}

export const MockWebPages: React.FC<MockWebPagesProps> = ({
  tab,
  config,
  onNavigate,
  onTogglePlaying,
  onToggleMute,
}) => {
  switch (tab.pageKind) {
    case 'swift-docs':
      return <SwiftDocsMock config={config} />;
    case 'github-repo':
      return <GitHubRepoMock config={config} onNavigate={onNavigate} />;
    case 'linear-app':
      return <LinearAppMock config={config} />;
    case 'essay-reader':
      return <EssayReaderMock />;
    case 'video-film':
      return (
        <VideoFilmMock
          isPlaying={tab.isPlayingAudio}
          isMuted={tab.isMuted}
          onTogglePlaying={onTogglePlaying}
          onToggleMute={onToggleMute}
          config={config}
        />
      );
    case 'web-search':
    default:
      return <WebSearchMock query={tab.query || tab.title} url={tab.url} onNavigate={onNavigate} />;
  }
};

function SwiftDocsMock({ config }: { config: DesignConfig }) {
  const [lang, setLang] = useState<'swiftui' | 'appkit'>('swiftui');
  const [copied, setCopied] = useState(false);
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];

  const swiftUiCode = `import SwiftUI
import WebKit

struct SequoiaWebCanvas: NSViewRepresentable {
    let url: URL
    let vibrancy: NSVisualEffectView.Material = .sidebar

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}`;

  const appKitCode = `import AppKit
import WebKit

final class BrowserWindowController: NSWindowController {
    private let webView = WKWebView()

    override func windowDidLoad() {
        super.windowDidLoad()
        window?.titlebarAppearsTransparent = true
        window?.styleMask.insert(.fullSizeContentView)
        window?.isMovableByWindowBackground = true
    }
}`;

  const activeCode = lang === 'swiftui' ? swiftUiCode : appKitCode;

  const handleCopy = () => {
    navigator.clipboard?.writeText(activeCode).catch(() => {});
    setCopied(true);
    window.setTimeout(() => setCopied(false), 1500);
  };

  return (
    <div className="flex h-full w-full overflow-hidden bg-white text-neutral-900 dark:bg-[#141518] dark:text-neutral-100">
      {/* Docs Sidebar */}
      <aside className="hidden w-[220px] shrink-0 overflow-y-auto border-r border-neutral-200/80 px-4 py-5 dark:border-white/[0.07] md:block macos-scroll">
        <p className="text-[11px] font-semibold tracking-tight text-neutral-400 dark:text-neutral-500">
          WebKit Framework
        </p>
        <nav className="mt-3 space-y-1 text-[12.5px]">
          {[
            { label: 'WKWebView', active: true },
            { label: 'WKWebViewConfiguration', active: false },
            { label: 'WKNavigationDelegate', active: false },
            { label: 'WKUserContentController', active: false },
            { label: 'WKWebsiteDataStore', active: false },
            { label: 'NSVisualEffectView', active: false },
          ].map((item) => (
            <div
              key={item.label}
              className={`rounded-md px-2.5 py-1.5 font-sf-mono text-[11.5px] ${
                item.active
                  ? 'bg-neutral-100 font-semibold text-neutral-900 dark:bg-white/[0.08] dark:text-white'
                  : 'text-neutral-500 dark:text-neutral-400'
              }`}
            >
              {item.label}
            </div>
          ))}
        </nav>
      </aside>

      {/* Main Docs Content */}
      <article className="flex-1 overflow-y-auto px-7 py-7 md:px-10 macos-scroll">
        <div className="max-w-[700px]">
          <p className="text-[12px] text-neutral-500 dark:text-neutral-400">
            Documentation / WebKit / Views
          </p>
          <h1 className="mt-2 font-sf-display text-[28px] font-semibold tracking-[-0.025em] text-neutral-950 dark:text-white">
            WKWebView
          </h1>
          <p className="mt-2.5 text-[14.5px] leading-relaxed text-neutral-600 dark:text-neutral-300">
            An object that displays interactive web content, such as for an in-app browser, paired
            with native macOS Sequoia window materials and zero-latency SwiftUI state transitions.
          </p>

          <div className="mt-4 flex flex-wrap items-center gap-2 text-[12px] text-neutral-500 dark:text-neutral-400">
            <span>macOS 15.0+</span>
            <span aria-hidden="true">·</span>
            <span>Swift 6.0</span>
            <span aria-hidden="true">·</span>
            <span>AppKit / SwiftUI</span>
          </div>

          <div className="mt-7 border-t border-neutral-200/80 pt-6 dark:border-white/[0.08]">
            <div className="flex items-center justify-between gap-3">
              <div className="flex items-center gap-1 rounded-lg bg-neutral-100 p-0.5 dark:bg-white/[0.06]">
                <button
                  type="button"
                  onClick={() => setLang('swiftui')}
                  className={`rounded-md px-2.5 py-1 text-[12px] font-medium transition-snappy whitespace-nowrap ${
                    lang === 'swiftui'
                      ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.12] dark:text-white'
                      : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                  }`}
                >
                  SwiftUI Bridge
                </button>
                <button
                  type="button"
                  onClick={() => setLang('appkit')}
                  className={`rounded-md px-2.5 py-1 text-[12px] font-medium transition-snappy whitespace-nowrap ${
                    lang === 'appkit'
                      ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.12] dark:text-white'
                      : 'text-neutral-500 hover:text-neutral-800 dark:text-neutral-400 dark:hover:text-neutral-200'
                  }`}
                >
                  AppKit Window
                </button>
              </div>

              <button
                type="button"
                onClick={handleCopy}
                className="flex items-center gap-1.5 rounded-md border border-neutral-200 px-2.5 py-1 text-[11.5px] font-medium text-neutral-600 transition-snappy hover:bg-neutral-50 dark:border-white/[0.1] dark:text-neutral-300 dark:hover:bg-white/[0.06]"
              >
                {copied ? <Check size={12} /> : <Copy size={12} />}
                <span>{copied ? 'Copied' : 'Copy'}</span>
              </button>
            </div>

            <pre
              style={{ borderRadius: `${radius.px}px` }}
              className="mt-3 overflow-x-auto border border-neutral-200/80 bg-neutral-50 p-4 font-sf-mono text-[12px] leading-relaxed text-neutral-800 dark:border-white/[0.07] dark:bg-[#0E0F12] dark:text-neutral-200"
            >
              <code>{activeCode}</code>
            </pre>
          </div>

          <div className="mt-7 grid grid-cols-1 gap-5 sm:grid-cols-2">
            <div className="border-t border-neutral-200/80 pt-3 dark:border-white/[0.08]">
              <h2 className="text-[13px] font-semibold text-neutral-900 dark:text-neutral-100">
                Gesture Navigation
              </h2>
              <p className="mt-1 text-[12.5px] leading-relaxed text-neutral-500 dark:text-neutral-400">
                Enable <code className="font-sf-mono text-[11.5px]">allowsBackForwardNavigationGestures</code> for native two-finger swipe physics on MacBook trackpads.
              </p>
            </div>
            <div className="border-t border-neutral-200/80 pt-3 dark:border-white/[0.08]">
              <h2 className="text-[13px] font-semibold text-neutral-900 dark:text-neutral-100">
                Material Backing
              </h2>
              <p className="mt-1 text-[12.5px] leading-relaxed text-neutral-500 dark:text-neutral-400">
                Pair <code className="font-sf-mono text-[11.5px]">.ultraThinMaterial</code> sidebars with opaque WebKit viewports for crisp text legibility.
              </p>
            </div>
          </div>
        </div>
      </article>
    </div>
  );
}

function GitHubRepoMock({
  config,
  onNavigate,
}: {
  config: DesignConfig;
  onNavigate: (url: string) => void;
}) {
  const [starred, setStarred] = useState(true);
  const starCount = starred ? 2841 : 2840;
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];

  const files = [
    { name: 'Sources/SequoiaShell', kind: 'dir', msg: 'Add .ultraThinMaterial sidebar vibrancy binding', time: '2 hours ago' },
    { name: 'Sources/WebKitBridge', kind: 'dir', msg: 'Wire WKWebView history & audio state publisher', time: '5 hours ago' },
    { name: 'Sources/CommandBar', kind: 'dir', msg: 'Instant fuzzy switcher with keyboard navigation', time: 'yesterday' },
    { name: 'Package.swift', kind: 'file', msg: 'Bump swift-tools-version to 6.0', time: '3 days ago' },
    { name: 'README.md', kind: 'file', msg: 'Document Design Spec JSON import workflow', time: '4 days ago' },
  ];

  return (
    <div className="h-full w-full overflow-y-auto bg-white px-7 py-7 text-neutral-900 dark:bg-[#111216] dark:text-neutral-100 md:px-10 macos-scroll">
      <div className="mx-auto max-w-[820px]">
        <div className="flex flex-wrap items-center justify-between gap-4 border-b border-neutral-200/80 pb-5 dark:border-white/[0.08]">
          <div>
            <div className="flex items-center gap-1.5 text-[15px]">
              <span className="text-neutral-500 dark:text-neutral-400">velo-browser</span>
              <span className="text-neutral-400">/</span>
              <span className="font-semibold text-neutral-950 dark:text-white">sequoia-webkit</span>
            </div>
            <p className="mt-1 text-[12.5px] text-neutral-500 dark:text-neutral-400">
              Native SwiftUI + WKWebView browser shell for macOS Sequoia · Swift 6 · MIT License
            </p>
          </div>

          <div className="flex items-center gap-2">
            <div
              style={{ borderRadius: `${radius.innerPx}px` }}
              className="flex items-center gap-1.5 border border-neutral-200 px-2.5 py-1.5 text-[12px] text-neutral-600 dark:border-white/[0.1] dark:text-neutral-300"
            >
              <GitBranch size={13} />
              <span className="font-sf-mono">main</span>
            </div>
            <button
              type="button"
              onClick={() => setStarred((s) => !s)}
              style={{ borderRadius: `${radius.innerPx}px` }}
              className="flex items-center gap-1.5 border border-neutral-200 bg-neutral-50 px-3 py-1.5 text-[12px] font-medium text-neutral-800 transition-snappy hover:bg-neutral-100 dark:border-white/[0.1] dark:bg-white/[0.05] dark:text-neutral-100 dark:hover:bg-white/[0.1]"
            >
              <Star
                size={13}
                className={starred ? 'fill-amber-400 text-amber-400' : 'text-neutral-400'}
              />
              <span>{starred ? 'Starred' : 'Star'}</span>
              <span className="font-sf-mono text-[11px] text-neutral-500 tabular-nums dark:text-neutral-400">
                {starCount.toLocaleString()}
              </span>
            </button>
          </div>
        </div>

        {/* File Tree */}
        <div
          style={{ borderRadius: `${radius.px}px` }}
          className="mt-6 overflow-hidden border border-neutral-200/80 dark:border-white/[0.08]"
        >
          {files.map((file, idx) => (
            <div
              key={file.name}
              className={`flex items-center justify-between gap-4 px-4 py-2.5 text-[12.5px] ${
                idx > 0 ? 'border-t border-neutral-200/70 dark:border-white/[0.06]' : ''
              } hover:bg-neutral-50 dark:hover:bg-white/[0.025]`}
            >
              <div className="flex min-w-0 items-center gap-2.5">
                {file.kind === 'dir' ? (
                  <Folder size={14} className="shrink-0 text-sky-500 dark:text-sky-400" />
                ) : (
                  <FileCode2 size={14} className="shrink-0 text-neutral-400" />
                )}
                <span className="truncate font-medium text-neutral-800 dark:text-neutral-200">
                  {file.name}
                </span>
              </div>
              <span className="hidden flex-1 truncate text-neutral-500 dark:text-neutral-400 sm:block">
                {file.msg}
              </span>
              <span className="shrink-0 text-[11.5px] text-neutral-400 tabular-nums">
                {file.time}
              </span>
            </div>
          ))}
        </div>

        {/* README */}
        <div className="mt-8 border-t border-neutral-200/80 pt-6 dark:border-white/[0.08]">
          <h2 className="font-sf-display text-[19px] font-semibold tracking-[-0.02em]">
            Sequoia WebKit Shell
          </h2>
          <p className="mt-2 text-[13.5px] leading-relaxed text-neutral-600 dark:text-neutral-300">
            Built for zero-bloat browsing on macOS 15+. Export your visual tokens directly from the
            Design Lab as <code className="font-sf-mono text-[12px]">design-spec.json</code> and
            drop the standalone SVG icon straight into your Xcode Asset Catalog.
          </p>
          <button
            type="button"
            onClick={() => onNavigate('https://developer.apple.com/documentation/webkit/wkwebview')}
            className="mt-4 text-[12.5px] font-medium text-blue-600 hover:underline dark:text-blue-400"
          >
            Read WKWebView SwiftUI integration docs →
          </button>
        </div>
      </div>
    </div>
  );
}

interface LinearIssue {
  id: string;
  title: string;
  status: 'in-progress' | 'todo' | 'done';
  area: string;
  estimate: string;
}

const INITIAL_ISSUES: LinearIssue[] = [
  { id: 'SEQ-104', title: 'Implement auto-slim 216pt frosted sidebar with Cmd+B toggle', status: 'done', area: 'Window Chrome', estimate: '2d' },
  { id: 'SEQ-108', title: 'Finalize macOS squircle icon geometry across 16px and 512px scales', status: 'in-progress', area: 'Brand', estimate: '1d' },
  { id: 'SEQ-112', title: 'Compare Unified Compact 42pt bar vs Classic tab strip ergonomics', status: 'in-progress', area: 'Navigation', estimate: '2d' },
  { id: 'SEQ-115', title: 'Add Spotlight Cmd+K fuzzy tab switcher with arrow key selection', status: 'done', area: 'Command Bar', estimate: '3d' },
  { id: 'SEQ-119', title: 'Wire WKWebView audio playback observer to tab indicator dot', status: 'todo', area: 'WebKit', estimate: '1d' },
  { id: 'SEQ-121', title: 'Generate SwiftUI Color & Material token file from Design Spec JSON', status: 'todo', area: 'Tooling', estimate: '1d' },
];

function LinearAppMock({ config }: { config: DesignConfig }) {
  const [filter, setFilter] = useState<'all' | 'in-progress' | 'todo' | 'done'>('all');
  const [issues, setIssues] = useState<LinearIssue[]>(INITIAL_ISSUES);
  const palette = PALETTE_SPECS[config.paletteId];
  const accentColor = config.theme === 'dark' ? palette.accentDark : palette.accentLight;

  const visible = filter === 'all' ? issues : issues.filter((i) => i.status === filter);

  const cycleStatus = (id: string) => {
    setIssues((prev) =>
      prev.map((item) => {
        if (item.id !== id) return item;
        const next: LinearIssue['status'] =
          item.status === 'todo' ? 'in-progress' : item.status === 'in-progress' ? 'done' : 'todo';
        return { ...item, status: next };
      })
    );
  };

  const completedCount = issues.filter((i) => i.status === 'done').length;

  return (
    <div className="flex h-full w-full flex-col bg-white text-neutral-900 dark:bg-[#111216] dark:text-neutral-100">
      <div className="flex flex-wrap items-center justify-between gap-3 border-b border-neutral-200/80 px-7 py-4 dark:border-white/[0.07]">
        <div>
          <h1 className="text-[15px] font-semibold tracking-[-0.015em]">
            Cycle 14 · Native Browser Shell
          </h1>
          <p className="mt-0.5 text-[12px] text-neutral-500 tabular-nums dark:text-neutral-400">
            {completedCount} of {issues.length} completed · Click any issue to cycle status
          </p>
        </div>

        <div className="flex items-center gap-1 rounded-lg bg-neutral-100 p-0.5 dark:bg-white/[0.06]">
          {(
            [
              ['all', 'All'],
              ['in-progress', 'In Progress'],
              ['todo', 'Todo'],
              ['done', 'Done'],
            ] as const
          ).map(([key, label]) => (
            <button
              key={key}
              type="button"
              onClick={() => setFilter(key)}
              className={`rounded-md px-2.5 py-1 text-[11.5px] font-medium transition-snappy whitespace-nowrap ${
                filter === key
                  ? 'bg-white text-neutral-900 shadow-xs dark:bg-white/[0.12] dark:text-white'
                  : 'text-neutral-500 hover:text-neutral-900 dark:text-neutral-400 dark:hover:text-neutral-200'
              }`}
            >
              {label}
            </button>
          ))}
        </div>
      </div>

      <div className="flex-1 overflow-y-auto px-3 py-2 macos-scroll">
        {visible.map((issue) => (
          <button
            key={issue.id}
            type="button"
            onClick={() => cycleStatus(issue.id)}
            className="flex w-full items-center justify-between gap-4 rounded-lg px-4 py-2.5 text-left transition-snappy hover:bg-neutral-50 dark:hover:bg-white/[0.035]"
          >
            <div className="flex min-w-0 items-center gap-3">
              {issue.status === 'done' ? (
                <CheckCircle2 size={15} style={{ color: accentColor }} className="shrink-0" />
              ) : issue.status === 'in-progress' ? (
                <Circle
                  size={15}
                  className="shrink-0 text-amber-500 dark:text-amber-400"
                  strokeDasharray="3 2"
                />
              ) : (
                <Circle size={15} className="shrink-0 text-neutral-400 dark:text-neutral-600" />
              )}
              <span className="shrink-0 font-sf-mono text-[11.5px] text-neutral-400 tabular-nums">
                {issue.id}
              </span>
              <span
                className={`truncate text-[13px] ${
                  issue.status === 'done'
                    ? 'text-neutral-400 line-through dark:text-neutral-500'
                    : 'font-medium text-neutral-800 dark:text-neutral-200'
                }`}
              >
                {issue.title}
              </span>
            </div>
            <div className="flex shrink-0 items-center gap-3 text-[11.5px] text-neutral-400">
              <span className="hidden sm:inline">{issue.area}</span>
              <span className="font-sf-mono tabular-nums">{issue.estimate}</span>
            </div>
          </button>
        ))}
      </div>
    </div>
  );
}

function EssayReaderMock() {
  const [serif, setSerif] = useState(true);

  return (
    <div className="h-full w-full overflow-y-auto bg-[#FAF9F7] px-7 py-10 text-neutral-900 dark:bg-[#141416] dark:text-neutral-200 macos-scroll">
      <article className="mx-auto max-w-[600px]">
        <div className="flex items-center justify-between text-[12px] text-neutral-500 dark:text-neutral-400">
          <span>Craft Notes · 4 min read</span>
          <button
            type="button"
            onClick={() => setSerif((s) => !s)}
            className="font-medium text-neutral-600 underline-offset-4 hover:underline dark:text-neutral-300"
          >
            {serif ? 'Switch to Sans' : 'Switch to Serif'}
          </button>
        </div>

        <h1
          className={`mt-5 text-[30px] font-semibold leading-[1.18] tracking-[-0.025em] text-neutral-950 dark:text-white ${
            serif ? 'font-serif' : 'font-sf-display'
          }`}
        >
          On Tactile Software and the Disappearance of Chrome
        </h1>

        <div
          className={`mt-6 space-y-5 text-[15.5px] leading-[1.75] text-neutral-700 dark:text-neutral-300 ${
            serif ? 'font-serif' : 'font-sf'
          }`}
        >
          <p>
            The finest desktop instruments share a quiet discipline: they respond within a single
            frame, frame the document with razor-thin precision, and never ask the user to admire
            the tool at the expense of the work.
          </p>
          <p>
            When designing a native macOS browser in SwiftUI and WebKit, every pixel of chrome must
            earn its permanence. Translucent materials borrow ambient warmth from the desktop behind
            the window, letting the sidebar recede while the active viewport holds complete optical
            clarity.
          </p>
          <p>
            Speed is not merely a benchmark metric; it is a tactile sensation. A 135-millisecond
            ease-out curve on a Command Bar feels effortless precisely because your eye never waits
            for a spring animation to settle before your fingers strike Enter.
          </p>
        </div>
      </article>
    </div>
  );
}

function VideoFilmMock({
  isPlaying,
  isMuted,
  onTogglePlaying,
  onToggleMute,
  config,
}: {
  isPlaying: boolean;
  isMuted: boolean;
  onTogglePlaying: (playing: boolean) => void;
  onToggleMute: () => void;
  config: DesignConfig;
}) {
  const [progress, setProgress] = useState(34);
  const [imgError, setImgError] = useState(false);
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];

  return (
    <div className="flex h-full w-full flex-col overflow-y-auto bg-[#0D0E12] px-7 py-7 text-neutral-100 macos-scroll">
      <div className="mx-auto flex w-full max-w-[780px] flex-col">
        <div
          style={{ borderRadius: `${radius.px}px` }}
          className="relative aspect-video w-full overflow-hidden border border-white/[0.08] bg-gradient-to-br from-neutral-900 via-slate-900 to-neutral-950"
        >
          {!imgError ? (
            <img
              src={DESIGN_FILM_IMG}
              alt="Sequoia Motion Study film frame showing frosted glass and titanium geometry"
              referrerPolicy="no-referrer"
              onError={() => setImgError(true)}
              className="h-full w-full object-cover"
            />
          ) : (
            <div className="flex h-full w-full items-center justify-center text-neutral-400">
              Sequoia Motion Study · 01:42
            </div>
          )}

          {/* Subtle bottom scrim with real working playback controls */}
          <div className="absolute inset-x-0 bottom-0 bg-gradient-to-t from-black/85 via-black/45 to-transparent px-5 pb-4 pt-12">
            <div className="flex items-center gap-3">
              <button
                type="button"
                onClick={() => onTogglePlaying(!isPlaying)}
                aria-label={isPlaying ? 'Pause film audio' : 'Play film audio'}
                className="flex h-8 w-8 items-center justify-center rounded-full bg-white text-neutral-950 transition-snappy hover:scale-105"
              >
                {isPlaying ? <Pause size={14} /> : <Play size={14} className="ml-0.5" />}
              </button>

              <button
                type="button"
                onClick={onToggleMute}
                aria-label={isMuted ? 'Unmute film audio' : 'Mute film audio'}
                className="flex h-8 w-8 items-center justify-center rounded-full bg-white/15 text-white transition-snappy hover:bg-white/25"
              >
                {isMuted ? <VolumeX size={14} /> : <Volume2 size={14} />}
              </button>

              <input
                type="range"
                min={0}
                max={100}
                value={progress}
                onChange={(e) => setProgress(Number(e.target.value))}
                aria-label="Film timeline scrubber"
                className="h-1 flex-1 cursor-pointer accent-white"
              />

              <span className="font-sf-mono text-[11px] text-neutral-300 tabular-nums">
                00:{String(Math.round((progress / 100) * 58)).padStart(2, '0')} / 01:42
              </span>
            </div>
          </div>
        </div>

        <div className="mt-5 flex flex-wrap items-start justify-between gap-4">
          <div>
            <h1 className="font-sf-display text-[19px] font-semibold tracking-[-0.02em] text-white">
              Sequoia Optical Materials — Motion Study
            </h1>
            <p className="mt-1 text-[12.5px] text-neutral-400">
              Design Systems Studio · 4K 60fps · {isPlaying ? (isMuted ? 'Playing (Muted)' : 'Playing Audio') : 'Paused'}
            </p>
          </div>
          <p className="text-[12px] text-neutral-400">
            Toggling playback updates this tab&apos;s live audio indicator.
          </p>
        </div>
      </div>
    </div>
  );
}

function WebSearchMock({
  query,
  url,
  onNavigate,
}: {
  query: string;
  url: string;
  onNavigate: (url: string) => void;
}) {
  const results = [
    {
      title: `WKWebView — Apple Developer Documentation`,
      domain: 'developer.apple.com/documentation/webkit/wkwebview',
      snippet: `Native SwiftUI and AppKit reference for embedding WebKit content, gesture physics, and macOS Sequoia material chrome related to "${query}".`,
      url: 'https://developer.apple.com/documentation/webkit/wkwebview',
    },
    {
      title: 'velo-browser/sequoia-webkit · Open Source SwiftUI Shell',
      domain: 'github.com/velo-browser/sequoia-webkit',
      snippet: 'Minimalist open-source macOS browser architecture demonstrating vertical sidebars, unified toolbars, and JSON design token pipelines.',
      url: 'https://github.com/velo-browser/sequoia-webkit',
    },
    {
      title: 'On Tactile Software and the Disappearance of Chrome',
      domain: 'essays.craft.do/tactile-software',
      snippet: 'Notes on 135ms ease-out transitions, optical clarity, and restraint in modern macOS desktop software.',
      url: 'https://essays.craft.do/tactile-software',
    },
    {
      title: 'Cycle 14 — Sequoia Browser Engineering Roadmap',
      domain: 'linear.app/sequoia-browser/cycle/14',
      snippet: 'Active issues tracking squircle icon refinement, tab strip ergonomics, and Spotlight command palette navigation.',
      url: 'https://linear.app/sequoia-browser/cycle/14',
    },
  ];

  return (
    <div className="h-full w-full overflow-y-auto bg-white px-7 py-8 text-neutral-900 dark:bg-[#111216] dark:text-neutral-100 md:px-10 macos-scroll">
      <div className="mx-auto max-w-[660px]">
        <p className="font-sf-mono text-[11.5px] text-neutral-400">{url}</p>
        <h1 className="mt-1.5 font-sf-display text-[22px] font-semibold tracking-[-0.02em]">
          {query}
        </h1>
        <p className="mt-1 text-[12.5px] text-neutral-500 dark:text-neutral-400">
          4 curated results · Instant mock navigation
        </p>

        <div className="mt-6 space-y-6">
          {results.map((item) => (
            <div
              key={item.url}
              className="border-t border-neutral-200/70 pt-5 dark:border-white/[0.07]"
            >
              <p className="font-sf-mono text-[11px] text-neutral-400">{item.domain}</p>
              <button
                type="button"
                onClick={() => onNavigate(item.url)}
                className="mt-1 text-left text-[15.5px] font-semibold text-blue-600 hover:underline dark:text-blue-400"
              >
                {item.title}
              </button>
              <p className="mt-1.5 text-[13px] leading-relaxed text-neutral-600 dark:text-neutral-400">
                {item.snippet}
              </p>
            </div>
          ))}
        </div>
      </div>
    </div>
  );
}
