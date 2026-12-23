# Psyche

Psyche is a local-first multi-agent iOS application combining an embedded ARM64 Linux usermode sandbox (`ish-arm64` + Alpine Linux + AOJIT), kernel-gated iOS native offloads, multi-bot / group-room orchestration, multi-provider LLM routing, and an embedded Go networking & backup stack (`rclone` + `Tailscale tsnet` + `nethub`).

## Repository Layout

- `src/ios/` — iOS app, extensions (`PsycheShare`, `PsycheFileProvider`, `AgentWidgetExtension`), and tests (`PsycheTests`, `PsycheUITests`, `PsycheTestHost`)
  - `Agent/` — Core chat runtime (`AIChatViewModel`, `ChatStore`), multi-bot & room engines (`Bots/`), browser automation (`BrowserUse/`), iCloud Sync V1/V2 (`Sync/`), encrypted backups (`Backup/`), background keep-alive (`Background/`), and App Intents (`Intents/`)
  - `Providers/` — LLM provider adapters (OpenAI/Responses, Anthropic, Gemini, xAI, Kimi Code, OpenRouter, GitHub Copilot, Antigravity), model selection, OAuth refresh, voice/TTS/ASR, and quota tracking
  - `NativeOffloads/` — Kernel-dispatched bridges from Linux guest commands to iOS native APIs (HealthKit, HomeKit, Calendar, Reminders, NFC, BLE, Vision, WeatherKit, AlarmKit, FFmpeg, etc.)
  - `iSH/` — Objective-C bindings (`ISHKernel`, `ISHShellExecutor`) and terminal emulator
  - `Views/` — SwiftUI + UIKit views, iOS 26 Liquid Glass components, and Design System
  - `default_mount/` — Files overlaid into the Alpine Linux guest (including `psyche-mcp-cli`)
  - `Debug/` & `Diagnostics/` — Debug JSON-RPC server (`#if DEBUG`), hang detector, crash signal handler, and resource samplers
- `deps/` — Native dependency build scripts and Go networking library
  - `rclone-mobile/` — Go module (`rclone` + `tsnet` + `nethub` + `netfs`) compiled into `Rclone.xcframework`
  - `aot/` — AOJIT recording docs/workloads (pre-recorded `.S` images are gitignored; see `deps/aot/README.md`)
  - `lame-3.100/` & `ffmpeg-patch/` — LAME and FFmpeg patches
- `scripts/` — Localization tooling, unit test runner (`ios-unit-tests.sh`), storage isolation static check (`static_check.py`), and `psyche-mcp-cli` Python tests
- `tasks/` — Rolling engineering logs (`todo.md`) and postmortem lessons (`lessons.md`)

## Building Native Dependencies & App (macOS / Xcode 26)

CI builds on `macos-26` via `.github/workflows/ios-build.yml` with `ish-arm64` pinned to an explicit commit (`ISH_ARM64_SHA`):

```bash
# 1. Build LAME & FFmpeg (LGPL)
./deps/build_lame.sh
./deps/build_ffmpeg.sh

# 2. Clone pinned ish-arm64 into deps/ish, then build libish + Alpine rootfs
./deps/build_ish.sh
./deps/prepare_alpine_rootfs.sh

# 3. Build Rclone + Tailscale + nethub XCFramework
./deps/build_rclone_ios.sh

# 4. Ensure provider xcconfig exists
cp -n src/ios/Configs/ProviderCustomization.xcconfig.example src/ios/Configs/ProviderCustomization.xcconfig
```

> **AOJIT note:** Pre-recorded `deps/aot/aot_*.S` assembly images are gitignored (~1 GB). Without them present locally or in CI, `deps/build_aot.sh` links an empty stub `libish_aot.a` and iSH runs on the standard gadget interpreter. See `deps/aot/README.md` for recording and ABI requirements.

## Quality Checks & Tests

```bash
# Storage-isolation static guard across src/ios/PsycheTests
python3 -I scripts/ios-unit-tests/static_check.py

# Go unit tests (netfs, nethub, rcloneroute, tsnet)
(cd deps/rclone-mobile && go test -tags ts_omit_logtail,ts_omit_portmapper ./netfs ./nethub ./rcloneroute ./tsnet)

# Python unit tests for psyche-mcp-cli (requires httpx; -B keeps default_mount clean)
python3 -B -m unittest discover -s scripts/tests/psyche-mcp-cli -v

# macOS isolated XCTest suite (uses entitlement-free PsycheTestHost + data guard)
./scripts/ios-unit-tests.sh
```

## License

GPL-3.0 (see `LICENSE` and `THIRD_PARTY_LICENSES.md`).
