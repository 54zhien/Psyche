# Original Grok Bot avatars

Psyche carries a faithful flat-render port of the official Grok Bot avatar
system, alongside the licensed hand-built Greek god avatars. All geometry,
eye projection, morph compositions, motion clips and state definitions are
generated from the official Grok release data and run as pure Swift — no
images, no web views, no network.

## What is included

| Feature | Official data | Swift |
| --- | --- | --- |
| Body silhouettes | 25 | `GrokShapeGeometry.generated.swift` |
| Ink colorways | 11 | `GrokShapeKit.swift` |
| Eye projection and expressions | 9 descriptors + morph ladders | `GrokFaceData.generated.swift`, `GrokFaceKit.swift` |
| Morph compositions | 13 | `GrokDecorKit.swift` |
| Motion clips | 28 clips / 6 tracks | `OlympusClips.generated.swift` |
| States | 53 | `OlympusStates.generated.swift` |

The runtime is split into three layers:

- **Shape** (`GrokShapeKit.swift`): closed blob loops, radial profiles,
  the 25 official silhouettes, official colorways, token parsing and the
  `GrokRGB` color type.
- **Face** (`GrokFaceKit.swift`): pure eye-loop sampling, expression state
  machine, through-blink lid ladders and the Grok fit table.
- **Decor + Engine** (`GrokDecorKit.swift`, `GrokEngine.swift`): the 13
  official morph compositions and the flat renderer. Every frame is an array
  of single-ink fills. Eyes are true even-odd cutouts in the body fill (the
  same geometry the reference player punches out of the body). No gradients,
  shadows, outlines or extra colors are introduced.

Motion fidelity follows the reference player: 120 Hz semi-implicit springs
for body morph (`ω = 14`), shape swap (`ω = 11`), spin (`ω = 14`), squash
anchor and zoom, Bezier clips sampled against the official duration, cubic
Bezier easings, shot-limited `progress` (2.5 s on / 1.5 s off) and `gather`
(2.0 s on / 1.5 s off), and the official 53-state graph. Idle/reduced-motion
settings render the still pose with explicit animation disabled.

## Where it is used

- **Soul icons** — `SoulIconView` accepts a stored icon token
  `grok:<shape>:<color>` (for example `grok:sphere:black` or
  `grok:cloud:orange`). Every existing surface (session list, chat header,
  settings, Bot editor, export) renders the matching Grok avatar. When a
  bot id is present, the live activity state drives the avatar through the
  same mapping as the Greek system; without a bot id it stays on `idle`.
- **Bot editor** — the avatar row offers "Choose Grok avatar…" next to the
  Greek picker. The picker shows the 132 pt stage, 25 shapes and 11
  colorways, and writes the chosen token back into `icon`.
- **Soul settings** — "Choose Grok Avatar…" in the icon dialog opens the same
  picker; the 72 pt profile preview uses the same animation and cutouts.

## Deterministic checks and preview

`GrokAvatarChecks.swift` is a Foundation-only executable exercised by
`ios-build.yml` ("Verify original Grok Bot avatars") and by
`grok-avatar-preview.yml`. `GrokContactSheet.swift` renders an HTML/SVG
design-review sheet:

- all 25 shapes × 11 colorways at idle,
- all 53 states on the default sphere,
- 13 morph compositions across time,
- 20/28/40/56/84 px legibility rows,
- all 11 colorways on a warm card.

Run locally on any Mac with Xcode 26:

```bash
xcrun swiftc \
  src/ios/Agent/Bots/GrokShapeGeometry.generated.swift \
  src/ios/Agent/Bots/GrokShapeKit.swift \
  src/ios/Agent/Bots/GrokFaceData.generated.swift \
  src/ios/Agent/Bots/GrokFaceKit.swift \
  src/ios/Agent/Bots/GrokDecorKit.swift \
  src/ios/Agent/Bots/GrokAvatarCatalog.swift \
  src/ios/Agent/Bots/OlympusGeometry.swift \
  src/ios/Agent/Bots/OlympusRig.swift \
  src/ios/Agent/Bots/OlympusClips.generated.swift \
  src/ios/Agent/Bots/OlympusStates.generated.swift \
  src/ios/Agent/Bots/OlympusFace.swift \
  src/ios/Agent/Bots/OlympusMotion.swift \
  src/ios/Agent/Bots/OlympusDecor.swift \
  src/ios/Agent/Bots/OlympusEngine.swift \
  src/ios/Agent/Bots/GrokEngine.swift \
  src/ios/PsycheTests/Standalone/GrokContactSheet.swift \
  -o build/grok-contact-sheet
mkdir -p build/grok
build/grok-contact-sheet build/grok/index.html
```

Pushing a branch that changes `Grok*.swift` triggers `Grok Avatar Preview`,
which runs the checks, builds the sheet and uploads
`grok-avatar-preview` as a workflow artifact. The full app build runs the
Grok checks as part of `ios-build.yml` on the normal CI triggers.

## Relationship to the Greek avatars

The Greek avatars (`docs/olympus-avatars.md`) remain untouched for users who
choose them. The two systems share the 28 motion clips / 53-state catalog
because the Greek figure drives the same official motion data; only the
silhouette, color and prop vocabulary differ. The default when no icon is
configured is unchanged (the existing Soul behavior).
