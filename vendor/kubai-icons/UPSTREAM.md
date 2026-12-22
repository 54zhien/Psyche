# Kubai Icons — line set (imported into the app icon system)

The app's interface icons are mapped from SF Symbols to the Kubai **line** style (24×24 grid, rounded 2pt strokes, `currentColor`).

- Source: https://github.com/kubai087/kubai-icons (https://icons.kubai.design/)
- Package: `kubai-icons-static@0.31.1` (`svg-line/`, npm) — every SVG in `Assets.xcassets/KubaiIcons/` comes from it unmodified except `currentColor` → `#000000` (needed by the asset-catalog SVG importer; rendering is `template`, so the glyph is tinted by the view).
- Upstream commit of the source tree at import time: `8bde6c8687e1de885dbdc1f220fc94f0857cbac5`
- Imported: 2026-12-22
- License: MIT — Copyright (c) 2026 Kubai087 and the Kubai Icons contributors (see `LICENSE-ICONS`). `LICENSING.md` in the upstream repository puts `icons-line/` and `packages/static` under MIT; the skill/website licenses do not apply to these icon files.

## In the app

- `src/ios/Assets.xcassets/KubaiIcons/` — 232 `kubai_<slug>.imageset` (slug uses `_` for `-`), template-rendering vector SVGs.
- `src/ios/Views/DesignSystem/PsycheKubaiIcons.swift` — `symbolToSlug` (SF Symbol → Kubai slug) and `PsycheKubaiIconView`.
- `PsycheIconView`, `PsycheLabel` and `PsycheIcon.uiImage(for:)` in `PsycheIcons.swift` resolve the Kubai asset first and fall back to the SF Symbol when unmapped.
