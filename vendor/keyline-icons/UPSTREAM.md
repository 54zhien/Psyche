# Keyline Icons (vendored)

Full upstream icon set stored as a local source icon library. The rounded **stroke** style is bundled into the iOS app (see below); the other families remain source-only.

- Source: https://github.com/keyline-icons/keyline-icons
- Site: https://keylineicons.com/icons
- Upstream commit: `27ee701951019fb6d876265d748f9a92c7467ec7`
- Imported: 2026-12-22
- License: MIT — Copyright (c) 2026 Keyline Icons (see `LICENSE`)

## Layout

| Path | Family | Count |
|---|---|---|
| `icons/stroke/<name>.svg` | Rounded, stroke (2px keyline) | 2,702 |
| `icons/two-tone/<name>.svg` | Rounded, two-tone | 2,702 |
| `icons/duotone/<name>.svg` | Rounded, duotone | 2,702 |
| `icons/fill/<name>.svg` | Rounded, fill | 2,702 |
| `icons/sharp/stroke/<name>.svg` | Sharp, stroke | 2,702 |
| `icons/sharp/two-tone/<name>.svg` | Sharp, two-tone | 2,702 |
| `icons/sharp/duotone/<name>.svg` | Sharp, duotone | 2,702 |
| `icons/sharp/fill/<name>.svg` | Sharp, fill | 2,702 |

Total: **21,616 SVG files** on a 24×24 grid; every color is `currentColor`, so the icons are tintable. All eight directories carry the same 2,702 icon names.

`README.md` in this directory is the unmodified upstream README.

## In the app

- `src/ios/Assets.xcassets/KeylineIcons/` — 225 `keyline_<slug>.imageset` (slug uses `_` for `-`), template-rendering vector SVGs copied from `icons/stroke/` with `currentColor` → `#000000`.
- `src/ios/Views/DesignSystem/PsycheKeylineIcons.swift` — `symbolToSlug` (368 SF Symbols → 225 Keyline slugs) and `PsycheKeylineIconView`.
- `PsycheIconView`, `PsycheLabel` and `PsycheIcon.uiImage(for:)` in `PsycheIcons.swift` resolve the Keyline asset first and fall back to the SF Symbol when unmapped.
