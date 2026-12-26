# Olympus portraits

Psyche ships the compiled vector archive in
`src/ios/Assets.xcassets/OlympusMotion.dataset`. The iOS build
uses the checked-in asset. Node is only used to edit or regenerate portraits.

From this directory, run the following commands with Node 24.

```sh
npm ci --ignore-scripts
npm run build
```

`poses-engine.cjs` contains the silhouettes and their motion functions.
`signature.cjs` drives individual landmarks such as wings, ears, petals and
the waist of the hourglass for errors, completions and tool calls. Cloud,
wave and wind use the original separate contour engines in `poses-engine.cjs`.
`poses.cjs` supplies the original cloud outline, its thinking transition and
Bloub eye matrices from the repository's `BloubFlatCore.swift`. See
`src/ios/Agent/Bots/Bloub-LICENSE.txt` for the upstream license.

The compiler samples each clip at 60 Hz, flattens the SVG transforms, and
keeps linear keyframes within 18/64 of a viewBox unit and 18/1024 opacity.
It starts a new run when the command sequence or paint order changes, or a
coordinate jumps more than 40 units between adjacent 60 Hz samples. This
prevents interpolation through a contour that has renumbered its vertices.

The first little-endian UInt32 gives the data offset in bytes. The UTF-8
JSON before that offset contains the character metadata, default inks and
per-activity byte ranges relative to the offset. Each range is a raw DEFLATE
stream. Its 16-bit words store drawing commands followed by key times in
milliseconds and delta-coded values. `OlympusMotion.swift` decodes the same
geometry for Core Animation and static Core Graphics portraits. Paint 0
uses the selected Bot colour and paint 1 the contrasting eye colour. Paint 2
(`transparent` in the source) erases the preceding portrait layers at that
point in the drawing order. Atlas uses this for the gaps around its front
orbit and satellite so the background shows through.

Keep character IDs in sync with `BotAvatarShape` and mode IDs with
`BloubActivity`. Thinking plays its entrance once and loops from 1.2 seconds.
The compiler preserves this key and closes the repeating three-dot track
independently of the entrance.
The caller returns to idle after wink and burst.
