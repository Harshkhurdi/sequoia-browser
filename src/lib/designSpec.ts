import type {
  CornerRadiusId,
  DesignConfig,
  LogoId,
  PaletteId,
  TabArchitecture,
  VibrancyId,
} from '../types/browser';

export interface PaletteSpec {
  id: PaletteId;
  name: string;
  swatchHex: string;
  accentDark: string;
  accentLight: string;
  accentSoftDark: string;
  accentSoftLight: string;
  swiftUiColor: string;
  squircleBgDark: [string, string];
  squircleBgLight: [string, string];
  squircleGlyphDark: string;
  squircleGlyphLight: string;
}

export const PALETTE_SPECS: Record<PaletteId, PaletteSpec> = {
  monochrome: {
    id: 'monochrome',
    name: 'Pure Monochrome',
    swatchHex: '#71717A',
    accentDark: '#E4E4E7',
    accentLight: '#18181B',
    accentSoftDark: 'rgba(255, 255, 255, 0.12)',
    accentSoftLight: 'rgba(24, 24, 27, 0.08)',
    swiftUiColor: 'Color.primary',
    squircleBgDark: ['#27272A', '#111113'],
    squircleBgLight: ['#27272A', '#141416'],
    squircleGlyphDark: '#FAFAFA',
    squircleGlyphLight: '#FAFAFA',
  },
  'macos-blue': {
    id: 'macos-blue',
    name: 'macOS Blue',
    swatchHex: '#007AFF',
    accentDark: '#0A84FF',
    accentLight: '#007AFF',
    accentSoftDark: 'rgba(10, 132, 255, 0.18)',
    accentSoftLight: 'rgba(0, 122, 255, 0.12)',
    swiftUiColor: 'Color.accentColor',
    squircleBgDark: ['#1D6FF2', '#0A47B5'],
    squircleBgLight: ['#257CFF', '#0A54CC'],
    squircleGlyphDark: '#FFFFFF',
    squircleGlyphLight: '#FFFFFF',
  },
  'obsidian-cyan': {
    id: 'obsidian-cyan',
    name: 'Obsidian Cyan',
    swatchHex: '#06B6D4',
    accentDark: '#22D3EE',
    accentLight: '#0891B2',
    accentSoftDark: 'rgba(34, 211, 238, 0.16)',
    accentSoftLight: 'rgba(8, 145, 178, 0.12)',
    swiftUiColor: 'Color(hex: "#22D3EE")',
    squircleBgDark: ['#111827', '#090D16'],
    squircleBgLight: ['#131C2B', '#0B111E'],
    squircleGlyphDark: '#38BDF8',
    squircleGlyphLight: '#38BDF8',
  },
  'warm-titanium': {
    id: 'warm-titanium',
    name: 'Warm Titanium',
    swatchHex: '#A69586',
    accentDark: '#D6C7B8',
    accentLight: '#736254',
    accentSoftDark: 'rgba(214, 199, 184, 0.16)',
    accentSoftLight: 'rgba(115, 98, 84, 0.12)',
    swiftUiColor: 'Color(hex: "#A69586")',
    squircleBgDark: ['#5C5248', '#332D27'],
    squircleBgLight: ['#6C6054', '#3F3831'],
    squircleGlyphDark: '#F7F3EE',
    squircleGlyphLight: '#F7F3EE',
  },
  emerald: {
    id: 'emerald',
    name: 'Forest Emerald',
    swatchHex: '#10B981',
    accentDark: '#34D399',
    accentLight: '#059669',
    accentSoftDark: 'rgba(52, 211, 153, 0.16)',
    accentSoftLight: 'rgba(5, 150, 105, 0.12)',
    swiftUiColor: 'Color(hex: "#10B981")',
    squircleBgDark: ['#106B52', '#083D2E'],
    squircleBgLight: ['#127A5E', '#0A4937'],
    squircleGlyphDark: '#ECFDF5',
    squircleGlyphLight: '#ECFDF5',
  },
};

export interface VibrancySpec {
  id: VibrancyId;
  label: string;
  swiftUiMaterial: string;
  nsVisualEffectMaterial: string;
  blurPx: number;
  darkSurfaceBg: string;
  lightSurfaceBg: string;
  darkChromeBg: string;
  lightChromeBg: string;
}

export const VIBRANCY_SPECS: Record<VibrancyId, VibrancySpec> = {
  'ultra-thin': {
    id: 'ultra-thin',
    label: 'Ultra Thin',
    swiftUiMaterial: '.ultraThinMaterial',
    nsVisualEffectMaterial: 'NSVisualEffectView.Material.hudWindow',
    blurPx: 28,
    darkSurfaceBg: 'rgba(20, 21, 26, 0.56)',
    lightSurfaceBg: 'rgba(248, 249, 251, 0.64)',
    darkChromeBg: 'rgba(18, 19, 24, 0.48)',
    lightChromeBg: 'rgba(246, 247, 250, 0.56)',
  },
  thin: {
    id: 'thin',
    label: 'Thin',
    swiftUiMaterial: '.thinMaterial',
    nsVisualEffectMaterial: 'NSVisualEffectView.Material.sidebar',
    blurPx: 22,
    darkSurfaceBg: 'rgba(22, 23, 28, 0.74)',
    lightSurfaceBg: 'rgba(246, 247, 249, 0.78)',
    darkChromeBg: 'rgba(20, 21, 26, 0.68)',
    lightChromeBg: 'rgba(242, 244, 247, 0.74)',
  },
  'solid-minimal': {
    id: 'solid-minimal',
    label: 'Solid Minimal',
    swiftUiMaterial: '.regularMaterial',
    nsVisualEffectMaterial: 'NSVisualEffectView.Material.windowBackground',
    blurPx: 10,
    darkSurfaceBg: 'rgba(23, 24, 28, 0.94)',
    lightSurfaceBg: 'rgba(247, 248, 250, 0.96)',
    darkChromeBg: 'rgba(20, 21, 25, 0.92)',
    lightChromeBg: 'rgba(242, 243, 246, 0.94)',
  },
};

export interface CornerRadiusSpec {
  id: CornerRadiusId;
  label: string;
  px: number;
  innerPx: number;
  swiftUiCornerStyle: string;
}

export const CORNER_RADIUS_SPECS: Record<CornerRadiusId, CornerRadiusSpec> = {
  crisp: {
    id: 'crisp',
    label: 'Crisp',
    px: 6,
    innerPx: 4,
    swiftUiCornerStyle: 'RoundedRectangle(cornerRadius: 6, style: .continuous)',
  },
  native: {
    id: 'native',
    label: 'Native',
    px: 10,
    innerPx: 7,
    swiftUiCornerStyle: 'RoundedRectangle(cornerRadius: 10, style: .continuous)',
  },
  soft: {
    id: 'soft',
    label: 'Soft',
    px: 14,
    innerPx: 10,
    swiftUiCornerStyle: 'RoundedRectangle(cornerRadius: 14, style: .continuous)',
  },
};

export interface LogoConceptMeta {
  id: LogoId;
  name: string;
  subtitle: string;
}

export const LOGO_CONCEPTS: LogoConceptMeta[] = [
  {
    id: 'prism-slash',
    name: 'Prism Slash',
    subtitle: 'Diagonal optical glass planes',
  },
  {
    id: 'kinetic-arc',
    name: 'Kinetic Arc',
    subtitle: 'Open precision ring with forward notch',
  },
  {
    id: 'velo-monolith',
    name: 'Velo Monolith',
    subtitle: 'Folded geometric chevron ribbon',
  },
  {
    id: 'pure-aperture',
    name: 'Pure Aperture',
    subtitle: 'Minimal optical lens with crisp negative space',
  },
];

export const LAYOUT_META: Record<
  TabArchitecture,
  { name: string; swiftUiPattern: string; barHeightPx: number; sidebarWidthPx: number | null }
> = {
  'vertical-sidebar': {
    name: 'Auto-Slim Vertical Sidebar',
    swiftUiPattern: 'NavigationSplitView + .ultraThinMaterial sidebar',
    barHeightPx: 40,
    sidebarWidthPx: 216,
  },
  'compact-top': {
    name: 'Unified Compact Top Bar',
    swiftUiPattern: 'WindowStyle(.hiddenTitleBar) + single 42pt ToolbarItemGroup',
    barHeightPx: 42,
    sidebarWidthPx: null,
  },
  'classic-top': {
    name: 'Classic Top Tabs + Slim Toolbar',
    swiftUiPattern: 'Custom NSTabViewController strip + 38pt NavigationToolbar',
    barHeightPx: 74,
    sidebarWidthPx: null,
  },
};

export const DEFAULT_DESIGN_CONFIG: DesignConfig = {
  theme: 'dark',
  tabArchitecture: 'vertical-sidebar',
  preferredTopLayout: 'compact-top',
  newTabMode: 'start-page',
  logoId: 'prism-slash',
  paletteId: 'monochrome',
  vibrancyId: 'ultra-thin',
  cornerRadiusId: 'native',
  sidebarCollapsed: false,
  showStartClock: true,
};

export function isTopTabLayout(arch: TabArchitecture): boolean {
  return arch === 'compact-top' || arch === 'classic-top';
}

export function toggleTabPosition(config: DesignConfig): DesignConfig {
  if (config.tabArchitecture === 'vertical-sidebar') {
    return {
      ...config,
      tabArchitecture: config.preferredTopLayout,
    };
  }
  return {
    ...config,
    tabArchitecture: 'vertical-sidebar',
    sidebarCollapsed: false,
  };
}

export function buildDesignSpecJson(config: DesignConfig) {
  const palette = PALETTE_SPECS[config.paletteId];
  const vibrancy = VIBRANCY_SPECS[config.vibrancyId];
  const radius = CORNER_RADIUS_SPECS[config.cornerRadiusId];
  const layout = LAYOUT_META[config.tabArchitecture];
  const logo = LOGO_CONCEPTS.find((l) => l.id === config.logoId) ?? LOGO_CONCEPTS[0];

  return {
    schemaVersion: '1.0.0',
    platform: 'macOS 15 Sequoia (SwiftUI + AppKit WKWebView)',
    exportedAt: new Date().toISOString(),
    brand: {
      logoId: logo.id,
      logoName: logo.name,
      logoDescription: logo.subtitle,
      appIconMask: 'macOS Continuous Squircle (22.37% corner radius)',
    },
    architecture: {
      tabLayout: config.tabArchitecture,
      tabLayoutLabel: layout.name,
      newTabBehavior: config.newTabMode,
      sidebarWidthPt: layout.sidebarWidthPx,
      toolbarHeightPt: layout.barHeightPx,
      windowCornerRadiusPt: 12,
      swiftUiContainerPattern: layout.swiftUiPattern,
    },
    materials: {
      vibrancyPreset: config.vibrancyId,
      swiftUiMaterial: vibrancy.swiftUiMaterial,
      appKitMaterial: vibrancy.nsVisualEffectMaterial,
      backdropBlurRadiusPt: vibrancy.blurPx,
    },
    geometry: {
      controlRadiusPreset: config.cornerRadiusId,
      controlRadiusPt: radius.px,
      nestedInnerRadiusPt: radius.innerPx,
      swiftUiShape: radius.swiftUiCornerStyle,
      spacingScalePt: {
        xs: 4,
        sm: 8,
        md: 12,
        lg: 16,
        xl: 24,
      },
    },
    appearance: {
      activePreviewMode: config.theme,
      paletteId: palette.id,
      paletteName: palette.name,
      swiftUiAccent: palette.swiftUiColor,
      tokens: {
        dark: {
          windowBackground: '#141519',
          viewportSurface: '#111216',
          chromeVibrancyFill: vibrancy.darkChromeBg,
          hairlineBorder: 'rgba(255, 255, 255, 0.09)',
          textPrimary: '#F4F4F6',
          textSecondary: '#A1A1AA',
          accent: palette.accentDark,
          accentTint: palette.accentSoftDark,
        },
        light: {
          windowBackground: '#F7F8FA',
          viewportSurface: '#FFFFFF',
          chromeVibrancyFill: vibrancy.lightChromeBg,
          hairlineBorder: 'rgba(15, 23, 42, 0.09)',
          textPrimary: '#111318',
          textSecondary: '#525866',
          accent: palette.accentLight,
          accentTint: palette.accentSoftLight,
        },
      },
    },
    typography: {
      uiFont: 'SF Pro Text / .system(.body)',
      displayFont: 'SF Pro Display / .system(.title2, design: .default)',
      monoFont: 'SF Mono / .system(.caption, design: .monospaced)',
      numericStyle: '.monospacedDigit()',
    },
    motion: {
      standardCurve: 'timingCurve(0.16, 1.0, 0.3, 1.0, duration: 0.135)',
      tabSwitchDurationMs: 135,
      commandBarPresentMs: 140,
    },
  };
}

export function buildStandaloneLogoSvg(logoId: LogoId, paletteId: PaletteId): string {
  const palette = PALETTE_SPECS[paletteId];
  const [bgStart, bgEnd] = palette.squircleBgDark;
  const glyphColor = palette.squircleGlyphDark;

  const glyphMarkup: Record<LogoId, string> = {
    'prism-slash': `
  <path d="M44 26L76 26L56 76L24 76Z" fill="${glyphColor}" fill-opacity="0.96"/>
  <path d="M59 42L82 42L68 76L45 76Z" fill="${glyphColor}" fill-opacity="0.38"/>`,
    'kinetic-arc': `
  <path d="M68.5 31.5A26 26 0 1 0 76 50" fill="none" stroke="${glyphColor}" stroke-width="9" stroke-linecap="round"/>
  <path d="M56 32L76 32L66 50Z" fill="${glyphColor}" fill-opacity="0.92"/>`,
    'velo-monolith': `
  <path d="M26 30L46 30L58 72L38 72Z" fill="${glyphColor}" fill-opacity="0.95"/>
  <path d="M54 30L74 30L58 72L46 50Z" fill="${glyphColor}" fill-opacity="0.45"/>`,
    'pure-aperture': `
  <circle cx="50" cy="50" r="24" fill="none" stroke="${glyphColor}" stroke-width="8.5"/>
  <path d="M50 26L61 44H39Z" fill="${glyphColor}" fill-opacity="0.28"/>
  <circle cx="50" cy="50" r="7" fill="${glyphColor}"/>`,
  };

  return `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 100 100" fill="none">
  <defs>
    <linearGradient id="squircleBg" x1="16" y1="8" x2="84" y2="92" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="${bgStart}"/>
      <stop offset="100%" stop-color="${bgEnd}"/>
    </linearGradient>
    <linearGradient id="rimHighlight" x1="50" y1="4" x2="50" y2="96" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.28"/>
      <stop offset="50%" stop-color="#FFFFFF" stop-opacity="0.04"/>
      <stop offset="100%" stop-color="#000000" stop-opacity="0.24"/>
    </linearGradient>
  </defs>
  <rect x="4" y="4" width="92" height="92" rx="22" fill="url(#squircleBg)"/>
  <rect x="4.75" y="4.75" width="90.5" height="90.5" rx="21.25" stroke="url(#rimHighlight)" stroke-width="1.5"/>
  ${glyphMarkup[logoId]}
</svg>`;
}
