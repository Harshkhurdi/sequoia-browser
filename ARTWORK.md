# Sequoia artwork inventory

Reviewed 24 December 2026 against [the public source snapshot](https://github.com/Harshkhurdi/sequoia-browser/tree/e983590e4ca4500dbbd09a9c8cf03aaf8b053900). All 26 local artwork files below matched the Git blobs in that snapshot. This review covers the repository, including its README previews. It does not certify a built app or external website.

**Owner statement.** The project owner confirms using their own prompts and project designs for the five Google AI images, logos and UI previews, with no third-party reference artwork. The prototype also uses separately licensed icons. This inventory documents provenance and grants no additional rights to images, trademarks or third-party material.

## Images and exports

Each original JPEG contains C2PA metadata identifying Google Generative AI and a SynthID watermark action. Each corresponding PNG has the same dimensions and identical decoded RGB pixels. Retain the originals for their metadata. The comparison did not authenticate the signatures or independently detect a watermark.

| Original JPEG | Matching export | Prototype use |
| --- | --- | --- |
| [album alabaster light](src/assets/images/album_alabaster_light_1797698716553.jpg) | [album-alabaster-light.png](design-assets/album-alabaster-light.png) | Alabaster Light cover |
| [album glass horizon](src/assets/images/album_glass_horizon_1797698715891.jpg) | [album-glass-horizon.png](design-assets/album-glass-horizon.png) | Glass Horizon cover |
| [design film frame](src/assets/images/design_film_frame_1797697655695.jpg) | [design-film-frame.png](design-assets/design-film-frame.png) | Mock film page and Optical Drift cover |
| [sequoia wallpaper dark](src/assets/images/sequoia_wallpaper_dark_1797697653726.jpg) | [sequoia-wallpaper-dark.png](design-assets/sequoia-wallpaper-dark.png) | Dark desktop and Midnight Silk cover |
| [sequoia wallpaper light](src/assets/images/sequoia_wallpaper_light_1797697653918.jpg) | [sequoia-wallpaper-light.png](design-assets/sequoia-wallpaper-light.png) | Light desktop |

The [desktop](src/components/MacOSStage.tsx), [mock pages](src/components/MockWebPages.tsx) and [player](src/lib/musicPlayer.ts) identify the uses above. Mock track names and credits are interface examples. They establish no rights to recordings.

**Open check.** Confirm the specific generation service, terms in effect at creation and any returned citations for existing public use and before further reuse. If Google AI Studio or the Gemini API was used, review the [applicable terms](https://ai.google.dev/gemini-api/terms#use-generated). The metadata alone does not identify the applicable agreement. Record the outcome without posting account details or private prompts.

## Marks and Finder icon

The five SVGs in [design-assets](design-assets/) use path data from the [design specification](src/lib/designSpec.ts) and local gradient references. Each has a corresponding PNG. The concepts are Kinetic Arc, Prism Slash, Prism Slash macOS Blue, Pure Aperture and Velo Monolith. The [prototype component](src/components/BrandLogo.tsx) and [native view](native/Sources/DesignSystem/BrandLogoView.swift) draw in-app variants.

The 1024 × 1024 representation in [AppIcon.icns](native/Resources/AppIcon.icns) matches [Prism Slash](design-assets/logo-prism-slash.png) in all four decoded RGBA channels. See the [icon build record](THIRD_PARTY_NOTICES.md#phase-0--finder-app-icon-provenance) for the intentional differences from the in-app mark. Review branding and potential confusion separately before adopting a mark for another product. No trademark search was performed.

## UI previews

The five UI previews show the dark compact toolbar, music player, tab settings, vertical sidebar and light mode. The [README](README.md) displays the last two and Prism Slash. The mock desktop and tabs contain example service names and icons. The prototype uses [Lucide and Feather](THIRD_PARTY_NOTICES.md#lucide-and-feather-notices) and [system font stacks](src/index.css). No font binaries were found in the reviewed tree. Preserve applicable credits and check embedded content and brand use when republishing. Keep personal account content and real browsing data out of captures.

## Verification and updates

Follow [the licensing checks](AGENTS.md#licensing-before-reuse) for changes. Verify the scope of each use, including the public repository, documentation and app resources. Record any missing permissions or corrections in [#27](https://github.com/Harshkhurdi/sequoia-browser/issues/27). If a right cannot be established, pause the affected use and arrange removal or a cleared replacement with the maintainer.

<details>
<summary>SHA-256 values for the 26 files reviewed</summary>

Recompute from the repository root with `shasum -a 256 design-assets/* native/Resources/AppIcon.icns src/assets/images/*.jpg`. A matching digest identifies the reviewed bytes. It cannot establish ownership.

| File | SHA-256 |
| --- | --- |
| [design-assets/album-alabaster-light.png](design-assets/album-alabaster-light.png) | `a1a54a906f8aacd3f487e78378a6877f4d6e2e6bf18878a210e8da8cfc4ab33b` |
| [design-assets/album-glass-horizon.png](design-assets/album-glass-horizon.png) | `fc975f22d5ce134055819543309284281f67686b4c9aac229db3f3bcd077a987` |
| [design-assets/design-film-frame.png](design-assets/design-film-frame.png) | `e4d5d0d0c322ddd5f1040cac23b8d6b6892b0809c12cb0fd209136ad69414692` |
| [design-assets/logo-kinetic-arc.png](design-assets/logo-kinetic-arc.png) | `2208d44db6a7791bf3b9677035b5153dd6e16210e86aea91f8782e03a3e80881` |
| [design-assets/logo-kinetic-arc.svg](design-assets/logo-kinetic-arc.svg) | `36cd81228683a24607f954613cccb3b61065c0bd77e7faf481aa44c07aa36846` |
| [design-assets/logo-prism-slash-macos-blue.png](design-assets/logo-prism-slash-macos-blue.png) | `8723a67b7a8dc9e9c21e1dc95fd65109bb9c96fc72b32c2f00bfb3e06291decb` |
| [design-assets/logo-prism-slash-macos-blue.svg](design-assets/logo-prism-slash-macos-blue.svg) | `a4242aa8e3934c6b30114958679890adb531f14d92a5d9f641feaa2929389749` |
| [design-assets/logo-prism-slash.png](design-assets/logo-prism-slash.png) | `b259feca27f99a17d67d69555cddeed7b1e602cf40e483658ea03114c46b5e62` |
| [design-assets/logo-prism-slash.svg](design-assets/logo-prism-slash.svg) | `2f80826241d3d7d00da4d48d292e04a2b91b4a3ccedd57795e95e13b88e780f3` |
| [design-assets/logo-pure-aperture.png](design-assets/logo-pure-aperture.png) | `921228888d5dcf573f73c865229899866a1d5ad8cf30b9f8423cf34b82d4b7c9` |
| [design-assets/logo-pure-aperture.svg](design-assets/logo-pure-aperture.svg) | `2ca9aeac19fbbe10e1a06318212a1f145757a406f716055a3676584de1a05b29` |
| [design-assets/logo-velo-monolith.png](design-assets/logo-velo-monolith.png) | `92d01df62c6c534beb61f358f8978e82a0647ed33a792c4e2ad92354e3ed87d1` |
| [design-assets/logo-velo-monolith.svg](design-assets/logo-velo-monolith.svg) | `a4bcae26d0b3f68a856e4b819e08561b910e0e735f8191a435d1a5bf41e66c16` |
| [design-assets/sequoia-wallpaper-dark.png](design-assets/sequoia-wallpaper-dark.png) | `2f56e1e0b9a74d3059ad6b778ce5ac8cc3ad9381516a85e091caedac4d1e0bf7` |
| [design-assets/sequoia-wallpaper-light.png](design-assets/sequoia-wallpaper-light.png) | `e385031aa6a7f92918c906e22dc9f2155cec23bcc988fc3a5f6cda6028fec378` |
| [design-assets/ui-dark-compact-top-bar.png](design-assets/ui-dark-compact-top-bar.png) | `d5143541914adf83c410287349c54103d98ea60ebe20f5ff1b2e2cd95ae96492` |
| [design-assets/ui-dark-music-player.png](design-assets/ui-dark-music-player.png) | `379c124868aafb3a6516dd201e5578c4ef53c632ccbbb3afa92c701132bbfb18` |
| [design-assets/ui-dark-settings-move-tabs.png](design-assets/ui-dark-settings-move-tabs.png) | `3975837d4f7d3b7f8d09eae3197444081637a733edc8b9b9834f626c32faa895` |
| [design-assets/ui-dark-vertical-sidebar.png](design-assets/ui-dark-vertical-sidebar.png) | `a86843408d53b6abd7c5852b3a47075613a3a143eae02ed9117cfa47297e6b3f` |
| [design-assets/ui-light-mode.png](design-assets/ui-light-mode.png) | `046c79ef80bf0c6ed02a3685195cb37fedb9afd8b47dd8b1be988241840fe62b` |
| [native/Resources/AppIcon.icns](native/Resources/AppIcon.icns) | `a85fba3d7868a278de0e311d4049aea2043d5b75a92369a2781fbc4f993d959c` |
| [src/assets/images/album_alabaster_light_1797698716553.jpg](src/assets/images/album_alabaster_light_1797698716553.jpg) | `fce6be576fc40a7034a45579ce45a20cb1bbc86472c66218abbe92515f7c43e8` |
| [src/assets/images/album_glass_horizon_1797698715891.jpg](src/assets/images/album_glass_horizon_1797698715891.jpg) | `7e94fd92c6abced0fa2fc84ceb20d37558af4ecbf300ad5cc27c750526595eca` |
| [src/assets/images/design_film_frame_1797697655695.jpg](src/assets/images/design_film_frame_1797697655695.jpg) | `be03d71022091aabd8d499b85c05df4ec74ee3f7a4aecf81777f401a43530e73` |
| [src/assets/images/sequoia_wallpaper_dark_1797697653726.jpg](src/assets/images/sequoia_wallpaper_dark_1797697653726.jpg) | `f6ae6db21b38040ab5a0c28feed2689d21f763b80ba1e5ea444f4930f9e83163` |
| [src/assets/images/sequoia_wallpaper_light_1797697653918.jpg](src/assets/images/sequoia_wallpaper_light_1797697653918.jpg) | `49cd9ddd7e26fef3e951499b6bc66634d326c22b1c95844e19ccfded42e9156e` |

</details>
