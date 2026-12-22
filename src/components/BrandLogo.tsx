import React from 'react';
import { BookOpen, Code2, Globe, Layers, Play, Search } from 'lucide-react';
import type { BrowserTab, LogoId, PaletteId, ThemeMode } from '../types/browser';
import { PALETTE_SPECS } from '../lib/designSpec';

interface BrandLogoProps {
  logoId: LogoId;
  paletteId: PaletteId;
  theme?: ThemeMode;
  variant: 'squircle' | 'mark' | 'mono';
  size?: number;
  className?: string;
}

function LogoGlyph({ logoId, color }: { logoId: LogoId; color: string }) {
  switch (logoId) {
    case 'prism-slash':
      return (
        <>
          <path d="M44 24L77 24L56 76L23 76Z" fill={color} fillOpacity="0.96" />
          <path d="M59 41L83 41L69 76L45 76Z" fill={color} fillOpacity="0.38" />
        </>
      );
    case 'kinetic-arc':
      return (
        <>
          <path
            d="M68.5 31.5A26 26 0 1 0 76 50"
            fill="none"
            stroke={color}
            strokeWidth="9.5"
            strokeLinecap="round"
          />
          <path d="M56 30L77 30L66.5 49Z" fill={color} fillOpacity="0.94" />
        </>
      );
    case 'velo-monolith':
      return (
        <>
          <path d="M25 28L46 28L58 73L37 73Z" fill={color} fillOpacity="0.96" />
          <path d="M54 28L75 28L58 73L46 50Z" fill={color} fillOpacity="0.44" />
        </>
      );
    case 'pure-aperture':
      return (
        <>
          <circle cx="50" cy="50" r="24" fill="none" stroke={color} strokeWidth="8.5" />
          <path d="M50 26L61 44H39Z" fill={color} fillOpacity="0.28" />
          <circle cx="50" cy="50" r="7" fill={color} />
        </>
      );
  }
}

export const BrandLogo: React.FC<BrandLogoProps> = ({
  logoId,
  paletteId,
  theme = 'dark',
  variant,
  size = 44,
  className = '',
}) => {
  const palette = PALETTE_SPECS[paletteId];
  const uid = React.useId().replace(/:/g, '');

  if (variant === 'mono') {
    return (
      <svg
        width={size}
        height={size}
        viewBox="0 0 100 100"
        fill="none"
        aria-hidden="true"
        className={className}
      >
        <LogoGlyph logoId={logoId} color="currentColor" />
      </svg>
    );
  }

  if (variant === 'mark') {
    const color = theme === 'dark' ? palette.accentDark : palette.accentLight;
    return (
      <svg
        width={size}
        height={size}
        viewBox="0 0 100 100"
        fill="none"
        aria-hidden="true"
        className={className}
      >
        <LogoGlyph logoId={logoId} color={color} />
      </svg>
    );
  }

  const [bgStart, bgEnd] = theme === 'dark' ? palette.squircleBgDark : palette.squircleBgLight;
  const glyphColor = theme === 'dark' ? palette.squircleGlyphDark : palette.squircleGlyphLight;

  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 100 100"
      fill="none"
      aria-hidden="true"
      className={className}
    >
      <defs>
        <linearGradient id={`sq-bg-${uid}`} x1="16" y1="6" x2="84" y2="94" gradientUnits="userSpaceOnUse">
          <stop offset="0%" stopColor={bgStart} />
          <stop offset="100%" stopColor={bgEnd} />
        </linearGradient>
        <linearGradient id={`sq-rim-${uid}`} x1="50" y1="4" x2="50" y2="96" gradientUnits="userSpaceOnUse">
          <stop offset="0%" stopColor="#FFFFFF" stopOpacity="0.32" />
          <stop offset="45%" stopColor="#FFFFFF" stopOpacity="0.06" />
          <stop offset="100%" stopColor="#000000" stopOpacity="0.28" />
        </linearGradient>
      </defs>
      <rect x="4" y="4" width="92" height="92" rx="22" fill={`url(#sq-bg-${uid})`} />
      <rect
        x="4.75"
        y="4.75"
        width="90.5"
        height="90.5"
        rx="21.25"
        stroke={`url(#sq-rim-${uid})`}
        strokeWidth="1.5"
      />
      <LogoGlyph logoId={logoId} color={glyphColor} />
    </svg>
  );
};

interface TabFaviconProps {
  faviconKey: BrowserTab['faviconKey'];
  logoId: LogoId;
  paletteId: PaletteId;
  size?: number;
}

export const TabFavicon: React.FC<TabFaviconProps> = ({
  faviconKey,
  logoId,
  paletteId,
  size = 14,
}) => {
  switch (faviconKey) {
    case 'start':
      return (
        <BrandLogo
          logoId={logoId}
          paletteId={paletteId}
          variant="mono"
          size={size}
          className="shrink-0 opacity-85"
        />
      );
    case 'swift':
      return <Code2 size={size} strokeWidth={1.9} className="shrink-0 text-orange-500 dark:text-orange-400" />;
    case 'github':
      return <Globe size={size} strokeWidth={1.9} className="shrink-0 text-neutral-700 dark:text-neutral-300" />;
    case 'linear':
      return <Layers size={size} strokeWidth={1.9} className="shrink-0 text-indigo-500 dark:text-indigo-400" />;
    case 'essay':
      return <BookOpen size={size} strokeWidth={1.9} className="shrink-0 text-emerald-600 dark:text-emerald-400" />;
    case 'video':
      return <Play size={size} strokeWidth={2} className="shrink-0 text-sky-500 dark:text-sky-400" />;
    case 'search':
    default:
      return <Search size={size} strokeWidth={1.9} className="shrink-0 text-neutral-500 dark:text-neutral-400" />;
  }
};
