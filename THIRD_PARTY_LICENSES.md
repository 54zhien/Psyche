# Third-Party Licenses

Psyche bundles, links, or depends on the following third-party components. Versions reflect the current source tree; license types were verified against each project's repository (GitHub license metadata / LICENSE files).

## Artwork and motion

| Component | Version / Source | License | Notes |
|---|---|---|---|
| [Keyline Icons](https://github.com/keyline-icons/keyline-icons) | Initial import at `a0a8c10a` and additional 4.0.1 glyphs at [`66e0f78e`](https://github.com/keyline-icons/keyline-icons/tree/66e0f78eaff361db7d118c36d36c6364c4b98021) | [MIT](src/ios/Views/DesignSystem/Keyline-LICENSE.txt) | Selected 24 × 24 SVG templates including filled controls |
| [Bloub](https://github.com/meowsora/bloub) | `83cfdbc8d8df77d43145796a80608363c0780134` | [MIT](src/ios/Agent/Bots/Bloub-LICENSE.txt) | Flat engine bundled from packages/core, rendered with JavaScriptCore and Core Graphics |

## Native C/C++ dependencies (`deps/`)

| Component | Version / Source | License | Notes |
|---|---|---|---|
| iSH (ARM64 fork) | `deps/ish` (not vendored in this repository; required to build the iOS sandbox) | **GPL-3.0** (post-`0e3a414` contributions also under GPL-2.0), with an App Store distribution exception (`LICENSE.IOS`) | Linux usermode emulation on iOS (ARM64 fork, aarch64 guest); core reason the app is GPLv3 |
| [rclone](https://github.com/rclone/rclone) | v1.75.0 (`deps/rclone-mobile/go.mod`), built by `deps/build_rclone_ios.sh` | **MIT**. Its Go module dependencies are mostly MIT / BSD / Apache-2.0 / ISC, plus **MPL-2.0** (`hashicorp/go-retryablehttp`, `go-cleanhttp`, `go-multierror`, `errwrap`, `go-uuid`, through the S3 backend) and **LGPL-3.0** (`cloudsoda/sddl`, through the SMB backend); versions pinned in `go.sum` | Backup remote destinations. Go links everything statically into one `Rclone.xcframework`; the source of every module is fetched from `go.sum` when building |
| [Tailscale](https://github.com/tailscale/tailscale) | `tailscale.com` v1.94.2 (`deps/rclone-mobile/go.mod`), with [wireguard-go](https://github.com/tailscale/wireguard-go) and the [gVisor](https://github.com/google/gvisor) network stack | **BSD-3-Clause** (wireguard-go **MIT**, gVisor **Apache-2.0**) | Embedded Tailscale node (`deps/rclone-mobile/tsnet`) for Settings > Network, statically linked into the same Go library as rclone; built with `ts_omit_logtail,ts_omit_portmapper` (no log upload, no UPnP / NAT-PMP). Signs in to the user's own Tailscale account; no control server is bundled |
| [FFmpeg](https://ffmpeg.org) | 6.1.2, built by `deps/build_ffmpeg.sh` | **LGPL-2.1-or-later** (built without `--enable-gpl` / `--enable-nonfree`) | Dynamic frameworks on iOS; keep the LGPL configuration |
| [LAME](https://lame.sourceforge.io) | 3.100, vendored at `deps/lame-3.100` | **LGPL-2.0-or-later** | MP3 encoder, linked into FFmpeg via `--enable-libmp3lame` |
| [cppjieba](https://github.com/yanyiwu/cppjieba) | vendored at iOS `Vendor/cppjieba` | **MIT** | Chinese word segmentation (header-only + dictionaries) |
| Alpine Linux minirootfs | downloaded at build time by `deps/prepare_alpine_rootfs.sh` | Aggregate of package licenses (musl **MIT**, BusyBox **GPL-2.0**, etc.) | Not stored in this repo; bundled into app builds as the default rootfs |
| Alpine packages for the AOJIT restore (`busybox`, `busybox-binsh`, `ssl_client` 1.37.0-r8; `musl`, `musl-utils` 1.2.5-r8) | Original signed Alpine 3.21 packages, vendored as binaries in `src/ios/AOJITRestore/` | **GPL-2.0-only** (BusyBox, ssl_client), **MIT** (musl) | Used by `restore.sh` to put a rootfs back on the exact builds the AOT images match; the Alpine mirror no longer carries these builds. Corresponding source: Alpine aports `main/busybox` and `main/musl` at the 3.21 release, and upstream [busybox.net](https://busybox.net) / [musl.libc.org](https://musl.libc.org) |

## iOS — Swift Package Manager dependencies

Direct packages declared in `src/ios/Psyche.xcodeproj`:

| Package | Version | Repository | License |
|---|---|---|---|
| SwiftAnthropic | 2.2.0 (exact) | https://github.com/jamesrochabrun/SwiftAnthropic | **MIT** |
| swift-cmark (`cmark-gfm`, `cmark-gfm-extensions`) | 0.7.1 | https://github.com/swiftlang/swift-cmark | **BSD-2-Clause** (with some MIT-licensed vendored files, see its `COPYING`) |
| SwiftMath | 1.7.3 | https://github.com/mgriebling/SwiftMath | **MIT** |
| RealTimeCutVADLibrary | 1.0.14 | https://github.com/helloooideeeeea/RealTimeCutVADLibrary | **MIT** |
| Kingfisher | 8.3.2 (exact) | https://github.com/onevcat/Kingfisher | **MIT** |
| Yams | 6.0.2 (exact) | https://github.com/jpsim/Yams | **MIT** |
| swift-collections (DequeModule) | 1.1.4 – <2.0.0 | https://github.com/apple/swift-collections | **Apache-2.0 with Runtime Library Exception** |
| Pow | 1.0.5 (exact) | https://github.com/EmergeTools/Pow | **MIT** |
| SwiftCSV | 0.10.0 (exact) | https://github.com/swiftcsv/SwiftCSV | **MIT** |
| Sentry | 8.55.1 (exact) | https://github.com/getsentry/sentry-cocoa | **MIT** |

RealTimeCutVADLibrary bundles [ONNX Runtime](https://github.com/microsoft/onnxruntime) (**MIT**), the [WebRTC audio processing](https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing) module (**BSD-3-Clause**) and the [Silero VAD](https://github.com/snakers4/silero-vad) model (**MIT**).

Transitive packages (pinned in `Package.resolved`), all **Apache-2.0**, maintained by Apple / the Swift Server Workgroup: `async-http-client`, `swift-algorithms`, `swift-asn1`, `swift-async-algorithms`, `swift-atomics`, `swift-certificates`, `swift-crypto`, `swift-distributed-tracing`, `swift-http-structured-headers`, `swift-http-types`, `swift-log`, `swift-nio` (+ `-extras`, `-http2`, `-ssl`, `-transport-services`), `swift-numerics`, `swift-service-context`, `swift-service-lifecycle`, `swift-system`.

## Bundled web/UI assets

| Asset | Location | License |
|---|---|---|
| KaTeX | iOS `src/ios/Resources/KaTeX/` | **MIT** |
| jieba dictionaries | iOS bundle | **MIT** (cppjieba distribution) |
| [models.dev](https://github.com/sst/models.dev) catalogue snapshot | iOS bundle (`assets/models-dev-api.json`, an offline copy of `https://models.dev/api.json`, refreshed at run time) | **MIT** |
| [tiktoken](https://github.com/openai/tiktoken) `cl100k_base` BPE ranks | iOS `src/ios/Shared/cl100k_base.tiktoken`; the tokenizer in `BPETokenizer.swift` is ported from tiktoken | **MIT** |
| [theSVG](https://github.com/glincker/thesvg) provider marks | [Pinned source SVGs](branding/provider-logos/sources.json), rendered into the iOS asset catalog | [MIT](branding/provider-logos/theSVG-LICENSE.txt). Brand names and marks remain the property of their respective owners. |

## Upstream behavior ports

Parts of Psyche's multi-bot runtime are adapted from open-source projects (source-code ports with modifications for Psyche's iOS architecture):

| Project | License | Adapted areas |
|---|---|---|
| [OpenMausBot](https://github.com/milind-soni/OpenMausBot) — Copyright 2026 Milind Soni and OpenMausBot contributors | **Apache-2.0** (including its `NOTICE` attributions) | `src/ios/Agent/Bots/` (bot models, room engine, handoff ledger/coordinator, prompt builder, thread tools, compaction summary, context rebuild, main-thread runtime) and related chat-runtime integration |
| [OpenBot](https://github.com/CopilotKit/OpenBot) — Copyright (c) 2026 CopilotKit | **MIT** | Bot prompt guidance, bot templates, bot guides/`read_guide`, context-summary helpers, and related chat-runtime integration in `src/ios/Agent/` |

The upstream license texts are available at https://github.com/milind-soni/OpenMausBot/blob/main/LICENSE (and `NOTICE`) and https://github.com/CopilotKit/OpenBot/blob/main/LICENSE. These files were modified for Psyche; they are not unmodified upstream copies.

## Removed / historical

- **swift-markdown-ui** (MIT) — formerly vendored under `deps/swift-markdown-ui`; no longer referenced by the Xcode project or imported by any source file, and is not part of the open-source tree.
