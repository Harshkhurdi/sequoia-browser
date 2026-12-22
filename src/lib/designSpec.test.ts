import test from 'node:test';
import assert from 'node:assert/strict';
import {
  buildDesignSpecJson,
  buildStandaloneLogoSvg,
  DEFAULT_DESIGN_CONFIG,
  isTopTabLayout,
  LOGO_CONCEPTS,
  toggleTabPosition,
} from './designSpec';

test('buildDesignSpecJson emits accurate SwiftUI materials, radii, and dual-theme tokens', () => {
  const spec = buildDesignSpecJson({
    ...DEFAULT_DESIGN_CONFIG,
    tabArchitecture: 'compact-top',
    vibrancyId: 'thin',
    cornerRadiusId: 'crisp',
    paletteId: 'macos-blue',
    logoId: 'kinetic-arc',
  });

  assert.equal(spec.brand.logoId, 'kinetic-arc');
  assert.equal(spec.architecture.tabLayout, 'compact-top');
  assert.equal(spec.materials.swiftUiMaterial, '.thinMaterial');
  assert.equal(spec.geometry.controlRadiusPt, 6);
  assert.equal(spec.appearance.tokens.dark.accent, '#0A84FF');
  assert.equal(spec.appearance.tokens.light.accent, '#007AFF');
});

test('buildStandaloneLogoSvg generates valid standalone SVG for all 4 logo concepts', () => {
  for (const concept of LOGO_CONCEPTS) {
    const svg = buildStandaloneLogoSvg(concept.id, 'obsidian-cyan');
    assert.ok(svg.startsWith('<?xml version="1.0"'));
    assert.ok(svg.includes('<svg xmlns="http://www.w3.org/2000/svg"'));
    assert.ok(svg.includes('</svg>'));
    assert.ok(svg.includes('#38BDF8'));
  }
});

test('toggleTabPosition moves tabs smoothly between Side and Top while honoring preferredTopLayout', () => {
  assert.equal(isTopTabLayout(DEFAULT_DESIGN_CONFIG.tabArchitecture), false);

  const movedTop = toggleTabPosition(DEFAULT_DESIGN_CONFIG);
  assert.equal(movedTop.tabArchitecture, 'compact-top');
  assert.equal(isTopTabLayout(movedTop.tabArchitecture), true);

  const movedBackSide = toggleTabPosition(movedTop);
  assert.equal(movedBackSide.tabArchitecture, 'vertical-sidebar');
  assert.equal(movedBackSide.sidebarCollapsed, false);

  const classicPref = toggleTabPosition({
    ...DEFAULT_DESIGN_CONFIG,
    preferredTopLayout: 'classic-top',
  });
  assert.equal(classicPref.tabArchitecture, 'classic-top');
});
