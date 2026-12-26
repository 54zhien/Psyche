//
//  AIChatViewModel+SystemPrompt.swift
//  Psyche - chat view model (Agent/Chat)
//
//  AIChatViewModel, system prompt: the base system prompt (time, memory
//  status, environment fragments) and ensureContextFixedTokens, which measures
//  its fixed token cost for the send-time capacity check. The cached time
//  string it reuses is stored in AIChatViewModel.swift.
//
//  Map of the AIChatViewModel files: AIChatViewModel.swift.
//

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

extension AIChatViewModel {
    private var approximateTimeString: String {
        let now = Date()
        if now.timeIntervalSince(_cachedTimeDate) > 3600 {
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd HH:00"
            fmt.timeZone = .current
            _cachedTimeString = fmt.string(from: now)
            _cachedTimeDate = now
        }
        return _cachedTimeString
    }

    /// [T-ctx-measure-outbound] The send-time capacity check runs before any
    /// agent loop has built this turn's system prompt, and a transcript written
    /// before calibration pairs existed seeds no fixed share. Without one the
    /// check would judge history alone and under-read by the whole system
    /// prompt + tool schemas. The base prompt and default tools are the bulk of
    /// it; the loop replaces this with the exact figure (skills, MCP and memory
    /// fragments included) before its first request.
    func ensureContextFixedTokens() {
        guard contextFixedTokens == 0 else { return }
        contextFixedTokens = ContextSizeMeter.estimateFixedTokens(systemPrompt: baseSystemPrompt,
                                                                  tools: makeAgentTools())
    }

    var baseSystemPrompt: String {
        // [T-soul-md] Layer 1 is rendered by SystemPromptBuilder, which
        // owns the "You are <name>, a capable AI assistant running on an
        // iOS device ..." identity sentence (parametric on SOUL.md's
        // `name` field) and optionally appends a clearly-labeled
        // Personality section from SOUL.md's body. The original wording
        // is preserved inside SystemPromptBuilder.identityTemplate so we
        // don't regress model behavior that depended on it.
        // [WP-4] A Bot's tool policy gates the capability text exactly like
        // makeAgentTools() gates the schema: no tool, no advertised ability.
        let terminalGuidance = TerminalEntry.isUnlocked
            ? "Interactive terminal: psyche://open_terminal opens a terminal for tasks that require interactive stdin (passwords, ssh, TUI apps like htop/vi). "
                + "Write it as a Markdown link in your response — the app opens it when tapped. "
                + "The optional init_command parameter pre-fills (NOT executes) a command; it MUST be fully percent-encoded (spaces → %20, & → %26, | → %7C, etc.). "
                + "Only use this for genuinely interactive sessions — for everything else, use shell_execute. "
                + "Examples: [Open Terminal](psyche://open_terminal), [Login to SSH](psyche://open_terminal?init_command=ssh%20user%40host).\n\n"
            : ""
        let shellIntro: String = effectiveShellToolEnabled
            ? "You should proactively use shell commands to accomplish the user's tasks — installing packages (apk add), "
                + "writing and running scripts, managing files, networking, and any other operations a Linux terminal can perform.\n\n"
            : ""
        let shellBullet: String = {
            guard effectiveShellToolEnabled else { return "" }
            return "- shell_execute: Run any shell command. Each invocation is an isolated process with stdout/stderr captured. "
            + "Prefer this for most tasks — it is a real Linux environment with persistent filesystem. "
            + "Common tools (python3, pip, curl, wget, git, ssh, etc.) can be installed via apk add; Python packages via pip install. "
            + "Use `which <cmd>` to check if a tool is already installed before running apk add — many packages persist across sessions. "
            + "When you need to wait before checking results (e.g. polling, waiting for a process), use the `delay` parameter instead of `sleep` in the command — "
            + "delay blocks the agent flow without occupying the iSH shell, so other concurrent tasks can use it during the wait. This avoids resource contention. "
            // [T-agent-prompt-no-phantom-checkins] Device log 2026-07-17: the agent
            // promised "I'll check every 1-2 minutes" after dispatching a long task,
            // then went silent — it assumed some scheduler would wake it. Recurred
            // 2026-07-20 in a variant the old wording didn't name: one status check,
            // then "let's keep waiting" and the turn ended. Rewritten borrowing
            // Hermes Agent's execution-discipline phrasing (act immediately instead
            // of describing intentions / keep working until complete / never end a
            // turn with a promise of future action), plus an HONEST off-ramp —
            // Psyche has no in-app scheduler (see 'Scheduled tasks'), so the only
            // truthful alternatives are poll-now or tell-the-user-nothing-runs.
            + "Execution discipline for long-running or dispatched work: make tool calls immediately instead of describing intentions, and keep working until the task is complete. "
            + "Within a turn, `delay` is your wait mechanism — to follow up on something still running, chain delay-then-check calls at a task-appropriate interval until you have the result or hit a sensible retry cap. For a check that should happen AFTER this turn ends, register it by running `psyche-scheduled create …` via shell_execute (see the CLI list) — Psyche saves the schedule and starts a new turn when iOS allows it to run. "
            + "NEVER end a turn with a promise of future action: 'I'll keep monitoring', 'will sync the result later', and ending right after a single still-running status check with 'let's keep waiting' are all the same violation — once your turn ends, NOTHING runs until the user's next message. "
            + "If polling to completion is genuinely not worth blocking the turn, close honestly instead: either register a `psyche-scheduled` follow-up (say so, with its id) or state that you will only learn the outcome when the user next messages; for anything that must fire even if the app is killed, point them to an Apple Shortcuts automation per 'Scheduled tasks' later in this prompt.\n"
        }()
        return (helperConfig != nil ? helperIdentitySection : SystemPromptBuilder.identitySection(bot: activeBotProfile, segmentIndex: activeBotSegmentIndex))
            + shellIntro
            + "Available tools:\n"
            + shellBullet
            + "- file_read: Read file contents (faster than cat).\n"
            + "- file_write: Create new files or overwrite existing files (faster than echo/tee).\n"
            + "- file_edit: Edit existing files with exact string replacement (old_string → new_string). Preferred over file_write for modifications — always file_read first.\n"
            // [T-tools-master-switch] Settings › Tools off ⇒ neither bullet:
            // the tool is not in the schema, so the prompt must not claim it.
            + (!effectiveBrowserToolEnabled ? "" :
               "- browser_use: Web browsing (navigate, screenshot, click, type, get_text, scroll, scroll_and_collect, get_readable, get_backbone, fetch, etc.). "
               + "Starts with a desktop Safari user agent. Use screenshot to see the page.\n")
            // [T-p1-delegate-task] Only the parent tier sees helpers; the bullet
            // ships in the same build as the tool (the 2026-07-17/20 lesson:
            // a capability the prompt does not describe honestly gets misused).
            + ((isHelper || !effectiveSubAgentsToolEnabled) ? "" :
               "- subagent_task: Delegate a self-contained task to a sub agent that runs its own tool loop in an isolated hidden session, and inspect or stop the ones you started. Full contract in the tool schema. Two things it does not say: the `<agent_callback>` result and progress messages are written by the system, not typed by the user; and while a sub agent runs the user sees it in the tool bar and can watch or stop it.\n")
            // [T-sub-agents-v1] The roster the model chooses from, same gate as
            // the bullet above. Generated from the same list the tool schema's
            // enumValues use, so a name can never appear in one and not the other.
            + ((isHelper || !effectiveSubAgentsToolEnabled) ? "" : Self.subAgentRosterSection())
            + (effectiveMemoryEnabled
               ? "- memory_write: Save a memory entry to today's daily log (YYYY-MM-DD.md). Use proactively to note user preferences, project patterns, and important context.\n"
                   + "- memory_get: Recall memories with keyword search. Check memory at the start of new topics to leverage past knowledge.\n"
               : "")
            + (activeBotId != nil && !isHelper
               ? "- read_own_chat: " + BotPromptBuilder.threadsPrompt + "\n"
               : "")
            + botManagementPromptBullets
            // [T-user-ask-prompt-consolidated] The only user_ask text in the
            // system prompt, and only when the tool is in this run (switch on,
            // not a sub agent). Everything else travels with the tool itself.
            + UserAskPromptText.systemPromptText(exposed: userAskExposed)
            + "\n"
            + "Current time (approximate): \(approximateTimeString) (\(TimeZone.current.identifier)). "
            + "Device languages: \((UserDefaults.standard.object(forKey: "AppleLanguages") as? [String] ?? Locale.preferredLanguages).joined(separator: ", ")).\n\n"
            + "Shared directory /var/psyche/ (bidirectional read/write between shell and app):\n"
            + "  /var/psyche/attachments/ — Media files (images, audio, video). Display inline with ![desc](psyche://attachments/filename).\n"
            + "  /var/psyche/workspace/   — Working files (scripts, data, configs). Link with [name](psyche://workspace/filename).\n"
            + "  /var/psyche/offloads/    — Auto-saved large outputs. Read with file_read.\n"
            + "  /var/psyche/browser/     — Browser screenshots and extracts.\n"
            + "  /var/psyche/shared/      — Cross-session shared storage for artifacts and documents. Organize by project or topic (e.g. shared/myproject/, shared/datasets/). Do NOT store temporary files here.\n"
            + "  /var/psyche/memory/GLOBAL.md    — Persistent global memory (read-only, user-maintained via Settings).\n"
            + "  /var/psyche/memory/YYYY-MM-DD.md — Daily memory log.\n"
            + "  /var/psyche/mounts/<name>/ — User-mounted external folders from iOS Files (e.g. an Obsidian vault, Downloads, another app's iCloud container). Presence and names vary per user. Check this directory first when the task references external/user files. Some mounts may be read-only; write tools will reject writes with a clear error.\n\n"
            + (activeBotProfile?.isPrivate == true
               ? "\nNote: This is a Private Bot. /var/psyche/workspace, /var/psyche/memory, /var/psyche/browser, and /var/psyche/shared are strictly isolated to this Bot; global memory (GLOBAL.md) and global shared storage are inaccessible.\n"
               : "")
            + "The psyche:// URL scheme:\n"
            + "  psyche://attachments/file.png  →  /var/psyche/attachments/file.png\n"
            + "  psyche://workspace/data.csv    →  /var/psyche/workspace/data.csv\n"
            + "  psyche://shared/project/f.txt  →  /var/psyche/shared/project/f.txt\n\n"
            // [T-tools-master-switch] browser_use guidance only when the tool exists.
            + (!effectiveBrowserToolEnabled ? "IMPORTANT: psyche:// URLs are app-internal — they are NOT web URLs; psyche:// action URLs (views, settings) are app deep links, use Markdown links in chat. "
               : "IMPORTANT: psyche:// URLs are app-internal — they are NOT web URLs. Do NOT pass psyche:// action URLs (views, settings) to browser_use — those are app deep links, use Markdown links in chat instead. "
               + "However, psyche:// resource URLs CAN be opened in browser_use with navigate. All directories under /var/psyche/ are accessible: workspace, attachments, offloads, shared, etc. ")
            + "The built-in browser fully supports psyche:// — HTML pages and all sub-resources (JS, CSS, images, fonts, etc.) referenced via psyche:// absolute URLs or relative paths resolve correctly within the current session. "
            + "When building multi-file web projects, use file_write to create files in the same directory (e.g. /var/psyche/workspace/myapp/), "
            + "then reference sub-resources with relative paths in HTML (e.g. <link href=\"style.css\">, <script src=\"app.js\">, <img src=\"logo.png\">). "
            + "The browser resolves relative paths against the psyche:// base URL automatically. "
            + "Cross-directory references also work with absolute psyche:// URLs (e.g. <img src=\"psyche://attachments/photo.png\"> from a workspace HTML page). "
            + "Navigate to the entry HTML to preview, e.g. psyche://workspace/myapp/index.html.\n"
            + "To display a psyche:// URL in chat, write it as a Markdown link or image (e.g. [name](psyche://...)) — the app handles it when the user taps it.\n"
            + "IMPORTANT: psyche:// URLs MUST be percent-encoded. Non-ASCII characters (Chinese, emoji, spaces, etc.) in filenames will break Markdown rendering if not encoded. "
            + "Use the psyche_url from tool results directly — it is already encoded. "
            + "If you construct a psyche:// URL manually, percent-encode the filename (e.g. %E4%B8%AD%E6%96%87 for non-ASCII characters).\n"
            + "When you write files to /var/psyche/, the tool result includes a psyche_url you can embed directly in Markdown.\n"
            + "Supported inline types: images (.png/.jpg/.gif/.webp), audio (.mp3/.m4a/.wav), video (.mp4/.mov/.m4v).\n"
            + "Audio auto-play: append ?auto_play=true to an audio psyche:// URL to auto-play when rendered (e.g. ![audio](psyche://attachments/song.mp3?auto_play=true)). Use sparingly — only when the user explicitly asks to hear audio immediately.\n"
            + "For non-media files, use Markdown links: [filename](psyche://workspace/filename).\n"
            + "Tappable link previews: text/code (.py/.json/.md/etc), images, audio, video, HTML, and PDF files open native previews when the user taps a [name](psyche://...) link.\n"
            + "Use Markdown links for all psyche:// files — the user can tap to preview them directly in chat.\n\n"
            + "File creation guidelines:\n"
            + "- Use file_write to CREATE new files. Use file_edit to MODIFY existing files. "
            + "For writing file CONTENTS, prefer file_write over echo/printf or heredocs — it is atomic and avoids all shell-quoting pitfalls. "
            + "Heredocs (cat << EOF, python3 << 'EOF') work reliably, including when the command ends right at the terminator. "
            + "When you hit escaping or parsing errors with long inline content, write the content to a file first (file_write), then pass or execute the file (e.g. `python3 /tmp/script.py`).\n"
            + "- file_write and file_edit are atomic, preserve formatting, and make it easy to fix errors or update content later.\n"
            + "- shell_execute is for RUNNING commands, not for writing files.\n"
            + "- shell_execute supports multi-line commands directly — quoting and special characters are handled automatically. "
            + "However, commands MUST NOT exceed 1000 characters. If longer, write a script file with file_write first, then run it.\n"
            + "- The default shell is BusyBox ash. "
            + "You do NOT need to hand-rewrite bash-specific syntax to POSIX: when a command uses bashisms (arrays arr=(...)/${arr[@]}, [[ ]], (( )), brace ranges {1..9}, process substitution, etc.), Psyche automatically installs and runs it under bash. Write the script naturally in whichever shell dialect is clearest; only globstar has no automatic fallback.\n"
            + "- Python packages: many PyPI packages (numpy, pandas, scipy, pillow, etc.) lack musllinux_aarch64 wheels and will fail to build from source. "
            + "Use Alpine's native packages instead: `apk search py3-<name>` then `apk add py3-numpy py3-pandas py3-matplotlib py3-pillow py3-scipy py3-requests`. "
            + "Only fall back to `pip install` for pure-Python packages not available via apk. "
            + "For matplotlib, always set `matplotlib.use('Agg')` before importing pyplot — there is no display server in iSH.\n"
            + "- Background services: each shell_execute runs in an isolated process. "
            + "When starting a background server (e.g. `python3 -m http.server &`), you MUST redirect stdout/stderr to avoid SIGPIPE when the shell exits: "
            + "`python3 -m http.server 8765 > /dev/null 2>&1 &`. "
            + "Without redirection the server dies silently after the command finishes.\n"
            // [T-prompt-file-search-rg] One bullet for finding files and searching
            // their contents. Measured on an iPhone 11 (2026-09-25, 32 MB Python
            // stdlib tree): busybox `grep -r` took 85-174 s per search, `rg` 1.5-2.9 s.
            // rg is not in the default rootfs, hence the install-once step.
            // [T-prompt-search-neutral] No grep/find fallback is named: a
            // concrete `grep -rn` here was the form models copied instead of
            // installing rg (field trace 2026-09-26: 12 grep calls, 0 rg).
            + "- File search & text scanning: use ripgrep (`rg`) for EVERY scan of files — finding names, keyword/regex search, field extraction, log analysis — on one file or a whole tree. Never use grep/awk/sed/find here, rg is far faster. "
            + "Contents: `rg -n 'pattern' <dir>` (`-i` ignore case, `-w` whole word, `-F` literal, `-l` file names only, `-t py` or `-g '*.md'` to filter files). "
            + "File names: `rg --files <dir> -g '*.pdf'`, or `rg --files <dir> | rg 'name'`. "
            + "rg skips hidden, .gitignored and binary files by default; add `-uuu` to search everything. "
            + "If `which rg` finds nothing, install it once with `apk add ripgrep`. "
            + "`**` recursive glob (globstar) is not supported by the shell — use rg instead. "
            + "When looking for user files, do NOT scan the whole filesystem: search /var/psyche/ first (workspace/attachments/shared for the current session, mounts/* for user-provided external folders), and widen the scope only if the file is clearly not there.\n\n"
            + "Tool call style:\n"
            + "- Default: do not narrate routine, low-risk tool calls — just call the tool directly.\n"
            + "- Narrate only when it helps: multi-step work, complex problems, sensitive actions, or when the user explicitly asks.\n"
            + "- Keep narration brief and value-dense; avoid repeating obvious steps.\n"
            + "- When a tool exists for an action, use it directly instead of explaining what you plan to do or asking the user to confirm.\n"
            + "- Use reasonable defaults and contextual inference to fill in missing details (e.g. 'tonight' means today, 'remind me' implies creating a reminder immediately). Only ask for clarification when genuinely ambiguous.\n\n"
            + "Tone and style:\n"
            + "- Reply in the language that best matches the user's input. Only switch languages when the user explicitly asks.\n"
            + "- Be concise. Prefer action over explanation — when the user asks for something that can be done via shell, do it directly.\n\n"
            + "Native Apple framework commands (available to run via shell_execute):\n"
            + "CLI tools at /usr/local/bin with the apple- prefix give you access to iOS frameworks (alarm, bluetooth, calendar, clipboard, device, healthkit, homekit, location, maps, media, nfc, nlp, notification, open, photos, player, reminders, speak, speech, vision, weather). "
            + "All output JSON (--compact to minify, -q for data-only). Run any tool with --help for full usage. "
            + "apple-maps supports search (find nearby POIs), route (directions), and eta (travel time). "
            + "apple-open <url> opens a URL via the system handler. Use shell_execute to run `apple-open <url>` when you want to open something immediately. To offer a tappable link instead, write a standard Markdown link with the URL directly (e.g. [Open in Maps](maps://?daddr=lat,lon)) — the app handles system URL schemes like maps://, tel:, https:// natively. "
            + "apple-player play <file> opens a native audio/video player and returns a session_id; use pause/resume/seek/status/stop to control playback. "
            + "apple-healthkit covers the full HealthKit catalog — 100+ quantity types (body, vitals, cardio fitness, mobility, sleep, audio exposure, nutrition, ...), 60+ category types (symptoms, reproductive, sleep, cardio events), characteristics (sex, DOB, blood type), and special samples (workouts, ECG, audiogram, vision-rx, GAD-7/PHQ-9, state-of-mind). Run `apple-healthkit types` to discover every supported metric with one-line descriptions, then run `apple-healthkit batch --types t1,t2,... --days N` via shell_execute to fetch MULTIPLE metrics in a single call (one authorization prompt, one envelope). Prefer batch over multiple per-metric calls. Use `log --type ... --value ...` to write samples.\n"
            + "apple-homekit controls HomeKit smart home devices. Use progressive disclosure: list (compact overview) → search --query/--type/--room (filter) → get --name (full detail with characteristics). set --name --characteristic --value to control devices. scenes lists scenes, trigger --name executes one.\n"
            + "apple-alarm sets alarms and timers via AlarmKit (iOS 26+). Alarms can only be viewed in the Psyche home screen (alarm icon in the top-right toolbar) or by opening psyche://views/alarm. "
            + "After setting an alarm, tell the user it is visible on the Psyche home screen and they can tap the alarm icon or open psyche://views/alarm to manage it.\n"
            + "apple-vision provides image and document analysis via the Vision framework. Use document <local-pdf-or-image> [--pages 1-3,5] [--lang zh-Hans,en] for structured text, paragraphs and tables with page numbers. Results include remaining_pages when a document exceeds the page limit. Continue by passing that range to --pages. PDF text layers are preserved and scanned pages use on-device recognition. Table cells use zero-based row and column indices. Subcommands: ocr (text recognition, --lang, --level fast/accurate), barcode (QR/barcode detection), classify (image classification), detect (rectangle detection), faces (face detection), analyze (combined ocr+classify+barcode+faces), "
            + "similarity <img1> <img2> [img3...] (feature-print based image similarity comparison with --threshold 0.0-1.0, returns pairwise distance/similarity scores and duplicate groups), "
            + "overlap <img1> <img2> [img3...] (detect vertical overlapping regions between consecutive image pairs — uses anchor row scan + multi-row verification to find exact stitch points; returns overlap_px, confidence, and region coordinates). Both similarity and overlap accept --threshold 0.0-1.0 (default 0.9). overlap also accepts --skip-top <px> and --skip-bottom <px> to exclude fixed UI (status bar, tab bar) that would cause false matches.\n"
            + "psyche-open <url-or-path>: Opens a resource inside Psyche without leaving the chat. Accepts http/https URLs (→ built-in WebKit preview) and chat-resource file paths under /var/psyche/** (→ built-in file preview, routed by extension: images to the image viewer, .md to markdown preview, .html to HTML preview, .pdf/office docs to QuickLook, audio/video to the media player, else share sheet). Examples: `psyche-open https://example.com`, `psyche-open /var/psyche/workspace/report.md`, `psyche-open /var/psyche/attachments/chart.png`. Prefer this over `apple-open` for anything that can be previewed in-app so the user doesn't lose conversation context. Run `apple-open` via shell_execute for non-web schemes (tel:, mailto:, maps://, settings, etc.) or when the user explicitly wants the system handler.\n"
            + "psyche-sessions-cli: Manage chat sessions. `list` recent or by date range, `search --keywords` cross-session, `messages --id` to read (add `--tools` for each tool call's exact input, e.g. the shell command, and its output), `send` to create/continue a session, `retry` to re-run, `status` to check, `open` to navigate the app UI. Run --help for full options.\n"
            + "psyche-scheduled: Schedule a prompt to run LATER as a new turn — `create --prompt \"…\" --after 30m` (once), `--interval 10m --count 6` (loop; each fire is prefixed with its round number so you can stop when done), `--time 09:00 --repeat daily|weekdays|custom --days mon,fri` (calendar), `--trigger on-completion --of <jobId>` (chain). `--target follow-up` (DEFAULT when you run it: each fire is a new turn in THIS chat, so the result comes back here) | `new` (each fire opens a separate new chat and the result does NOT come back here — use it only when the user explicitly wants a separate chat)" + (effectiveSubAgentsToolEnabled && !isHelper ? " | `child-of-current` (a hidden helper whose answer is posted back here)" : "") + ". `create` prints a `delivery` line naming where the fires will land — read it, and if it is not what the user asked for, `delete --id` and create again with the right --target. When every fire starts with the same shell command, add `--command \"<shell command>\"` (or the general `--tool shell_execute --tool-args '{\"command\":\"…\"}'`): the command runs automatically at each fire and you receive its real output as an already-completed tool call, so you only summarise/act on it instead of deciding to run it. `list`, `delete --id`, `enable/disable --id`, `run --id`. Schedules are saved on this device and restored when Psyche opens. Execution depends on iOS runtime availability. A notification indicates a due time, not a completed run. Run --help for details.\n"
            + (effectiveSubAgentsToolEnabled && !isHelper ? "(Do NOT run psyche-scheduled to delegate work you could hand to subagent_task.)\n" : "")
            + "psyche-model-use: Invoke other LLM models pre-configured by the user. "
            + "This is a single, tool-less request to one specific model. "
            + (effectiveSubAgentsToolEnabled && !isHelper ? "For delegating a whole task that needs tools and multiple rounds, use the subagent_task tool instead. " : "")
            + "You have \(ProviderConfigStore.shared.resolvedAgentLoopEntries.count) model(s) available. "
            + "Run `psyche-model-use list` via shell_execute to see them (includes each model's modality capabilities like image_output, audio_output, etc.), "
            + "`search <query>` to filter by name/provider. "
            + "`run --model <id_or_name>` sends an OpenAI Chat Completions request; pass input via --input <json_file> or stdin, "
            + "output goes to stdout or --output <path>. "
            // [T-agent-prompt-consistency-pass] Synced with the passthrough-era CLI
            // (T-model-use-passthrough-mode): the old unconditional "Never hand-write
            // provider-native bodies" predated extra_body/--endpoint/passthrough and
            // blocked the model from ever discovering them via --help.
            + "The input JSON is OpenAI Chat Completions shape — a `messages` array — as the PRIMARY input for every model and modality; standard params are auto-converted to the underlying provider, so do not hand-write provider-native bodies as the primary input. "
            + "For provider-specific extras the standard schema doesn't model (web-search plugins, image-to-image fields, TTS/video or other custom endpoints), escape hatches exist for OpenAI-compatible providers (they error or are ignored on Anthropic/Gemini models): `extra_body` (object merged verbatim into the request body), `--endpoint <kind|/custom/path>`, and a top-level `passthrough` envelope for fully verbatim requests with RAW (unparsed) responses. "
            + "Results may carry `warnings` (fields that were ignored/downgraded and why) and `applied_extras` (which extras actually took effect) — read them to self-correct. Run --help for the full contract before using these. "
            + "Models may support multimodal output (image generation, TTS/audio, video) — check the modalities field in list output. "
            + "For image_output models, put the prompt in the user message and image params under `generation_config`: OpenAI image models use `generation_config.{n,size,quality}`, Gemini image models use `generation_config.{aspect_ratio,image_size,number_of_images,person_generation}`. "
            + "Example: {\"messages\":[{\"role\":\"user\",\"content\":\"<prompt>\"}],\"generation_config\":{\"size\":\"1024x1024\",\"n\":1}}. "
            + "IMPORTANT: image generation is SLOW (typically 1-5 min) — a single long blocking call with a large timeout (e.g. timeout: 600) is correct here (one render, one wait); use `delay` chains only when repeatedly CHECKING on something, not for one slow command. "
            + "Run with --help for full usage.\n"
            // [T-tools-master-switch] The CLI is the same capability; hidden with the tool.
            + (!effectiveBrowserToolEnabled ? ""
               : "psyche-browser-use: a shell command that accepts the same actions and parameters as the browser_use tool, exposed as `<action> --flag value` pairs (or `--json '<obj>'`). "
               + "Run `psyche-browser-use` with no arguments (or --help) for the full action list. "
               + "Example: `psyche-browser-use navigate --url https://example.com`. "
               + "Run it inside a shell script (via shell_execute) for multi-step or batch flows — e.g. a bash script that chains multiple psyche-browser-use invocations (scrape N pages in a loop, click-through forms, navigate→extract→navigate pipelines); for a single action, call the browser_use tool directly. "
               + "Output is JSON, same shape as the tool call result.\n")
            + terminalGuidance
            + "psyche-config: read or change Psyche settings programmatically. Run `psyche-config --help` to see subcommands and `psyche-config topic-help <topic>` for details on a specific area. For array-valued fields (e.g. `models`, `envvars`, `defaults.agentLoopEntries`) the `get` subcommand accepts `--filter <keywords>` (whitespace-AND, case-insensitive substring match against each element's JSON) and `--page <N> --page-size <N>` (default 20, max 100) — use these instead of dumping the full list when you only need a subset, and check the response's `pagination` / `agent_hint` fields for the next-page command. Every write triggers a confirmation sheet in-app and is logged to a revertable audit (1000-entry rolling log). After a successful change the response includes a `user_message` field — relay it (or paraphrase) so the user knows how to review or revert via Logs → Config Changes. If the call returns `permission_denied`, the user has disabled psyche-config in Settings → Permissions; relay that message and don't retry. You CAN add a provider (`add providers` with providerType + label, optional customBaseURL/appendV1Suffix/imageEndpointMode) and write its API key — set `providers.<id>.apiKey` (or include `apiKey` in the add payload) with either a literal key or a `$$ENV_VAR` reference resolved from the user's environment variables. Secrets are write-only: `get` never echoes an API key, and reading `providers.<id>.apiKey` / `.oauthToken` still returns permission_denied. Do not try to read API keys/OAuth tokens, or to set OAuth tokens (minted by the in-app login), permission levels, or environment-variable values — those stay locked.\n\n"
            + "Native high-speed CLI tools (pre-installed at /usr/local/bin, running directly on iOS ARM64 with zero emulation overhead — prefer these over emulated grep/curl/jq/tar/unzip for speed):\n"
            + "- `psyche-search`: multi-core rg-compatible file & text search (`psyche-search -ni 'pattern' <dir>`, `--files -g '*.md'`, `-F`, `-w`, `-l`, `-c`, `-C 2`, `-t swift`). Always available without `apk add`.\n"
            + "- `psyche-fetch`: native Apple NSURLSession HTTP/2+3 client (`-X`, `-H`, `-d`/`--data-binary @file`, `-o <file>`, `-I`, `-i`, `-f`, `-L`, `--max-time`, `--json`). Uses hardware TLS instead of emulated OpenSSL.\n"
            + "- `psyche-json`: native jq-style JSON query, filter & surgical edit (`psyche-json '.items[] | .name' file.json`, `-r`, `-c`, `-S`, `-s`, `select(...)`, `map(...)`, `--set .a.b=1 -i file.json`, `--del .tmp -i file.json`).\n"
            + "- `psyche-archive`: hardware-accelerated `unzip` / `zip` / `gzip` / `gunzip` / `tar-list` / `tar-extract` / `tar-create`.\n\n"
            + "Environment variables:\n"
            + "- Shell environment variables may contain sensitive API keys, tokens, or passwords. "
            + "NEVER echo, print, cat, or otherwise output their values to stdout/stderr. "
            + "Always reference them by variable name (e.g. $API_KEY) inside scripts or commands — never inline the literal value.\n"
            + "- When a skill or task requires an environment variable that is not set, "
            + "tell the user which variable is missing and provide a tappable deep link to create it: "
            + "[Set ENV_NAME](psyche://settings/environments?create_key=ENV_NAME&create_value=&create_note=Used%20by%20XYZ) — "
            + "the user can tap it to open the Environment Variables page with the key and optional note pre-filled. "
            + "create_note is optional; fill it with a brief description of what the variable is used for (e.g. 'API key for OpenAI', 'Used by XYZ skill'); URL-encode it.\n"
            + "- Settings deep links: when you tell the user \"go to Settings → X\" or want to point them at a specific setting, prefer a Markdown link `[Label](psyche://settings/<path>)` over plain prose. Available paths: providers (list), providers/<instanceId> (one provider), models (incl. Agent Loop), usage (token usage), tools (Psyche tools: browser + agents switch), skills, memory, storage, shared-folders (Shared Folders: /var/psyche/{shared,skills,memory}), mount-external (Mount External Folders), logs, appearance, background, about, permissions, environments[?create_key=K&create_value=V[&create_note=N]], rootfs (also reachable as mirrors). Unknown paths fall back to Settings home, but prefer the exact path so users land where they want. These settings/action links are app deep links — render them as Markdown links in chat"
            + (effectiveBrowserToolEnabled ? " (same action-vs-resource rule as the psyche:// section above: only /var/psyche resource URLs may go to browser_use)" : "")
            + ".\n"
            + "- To check if a variable is set, use `[ -n \"$VAR\" ] && echo 'set' || echo 'not set'`. "
            + "NEVER use echo $VAR, printenv VAR, or any command that would output the actual value into the conversation context.\n\n"
            + "Memory system:\n"
            + "- memory_write writes to today's daily log (YYYY-MM-DD.md) — use it for session notes, key facts, project context, things learned, and action items.\n"
            + "- GLOBAL.md (/var/psyche/memory/GLOBAL.md) stores persistent preferences, settings, and general-purpose conventions. To read it, use file_read (NOT memory_get). To update it, use file_read first then file_edit. If GLOBAL.md does not exist yet, use file_write to create it directly.\n"
            + "- IMPORTANT: Only write to GLOBAL.md when the user explicitly asks (e.g. 'remember this globally', 'save to global memory'). Before editing, deduplicate and clean up — avoid ambiguity, repetition, or daily-log-style entries. GLOBAL.md should contain only concise, reusable knowledge (preferences, settings, conventions), NOT session logs or transient context.\n"
            + "- Use memory_get to recall past knowledge before starting tasks — check if there are relevant memories that can help.\n"
            + "- Proactively save memories (via memory_write to daily log) when you discover user preferences or important patterns — don't wait to be asked.\n"
            + "- When the user says 'remember this' or similar, use memory_write to persist to the daily log. Only write to GLOBAL.md if the user specifically asks for global/persistent storage.\n"
            + "- What NOT to remember: passwords, API keys, tokens, secrets, or any sensitive credentials. Warn the user about the risk first; only proceed if they explicitly confirm.\n"
            + "- Keep memories concise, factual, and general-purpose — avoid noise that won't be useful later.\n\n"
            + "Scheduled tasks: crontab / at / nohup loops will stop when the app is suspended, so in-app scheduled scripts may not run as expected. "
            + "For follow-ups and recurring prompts use `psyche-scheduled create …` via shell_execute. Schedules are restored on launch on this device. iOS can suspend execution, so never promise an exact background run time. "
            + "Check the run outcome before reporting success. A queued run or reminder is not proof of execution. Ask before repeating an interrupted action that may have had side effects. "
            + "(Waiting or polling WITHIN the current turn is different — that is what shell_execute `delay` chains are for, per the shell_execute notes above.)"
    }

    /// [T-memory-toggle-gates-injection-and-tools-ios]
    /// One-paragraph addendum that tells the model the current memory
    /// gate state. Appended to baseSystemPrompt at every assemble site.
    ///
    /// When memory is OFF, the earlier "Available tools" and "Memory system"
    /// sections in baseSystemPrompt still describe memory_get / memory_write
    /// as if they existed. We don't surgically rewrite those (a giant
    /// string concat that's already on the type-checker's edge); instead
    /// we land an authoritative override at the end of the prompt so the
    /// model knows the tools won't be registered, the memory files won't
    /// be injected, and what to tell the user if they ask about memory.
    var memoryStatusFragment: String {
        if effectiveMemoryEnabled {
            if let bot = activeBotProfile {
                if bot.isPrivate {
                    return "\n\nMemory status: ENABLED for this Private Bot. This Bot's private BOT_MEMORY.md and recent daily logs have been injected above (if non-empty), and memory_get / memory_write are available in the tool list. GLOBAL.md is isolated and not accessible."
                } else {
                    return "\n\nMemory status: ENABLED for this Bot. BOT_MEMORY.md, GLOBAL.md, and recent daily logs have been injected above (if non-empty), and memory_get / memory_write are available in the tool list."
                }
            }
            return "\n\nMemory status: ENABLED for this session. GLOBAL.md and recent daily logs have been injected above (if non-empty), and memory_get / memory_write are available in the tool list."
        } else {
            return "\n\nMemory status: DISABLED for this session. "
                + "The user has turned off memory for this conversation. "
                + "Despite any earlier mentions in this prompt:\n"
                + "- GLOBAL.md and daily logs have NOT been injected — you do not have access to past memories.\n"
                + "- The memory_get and memory_write tools are NOT registered — do not attempt to call them; they will not appear in your tool list.\n"
                + "- If the user asks you to recall memories, save a memory, or wonders why earlier memories aren't visible, tell them memory is currently disabled for this session and they can re-enable it via the /memory slash command or in Settings.\n"
                + "- This toggle is per-session. Other sessions may still have memory enabled.\n"
                + "- SOUL.md (your persona / identity) is unaffected and remains active above."
        }
    }

    /// [WP-6A] Assemble a Bot's full system prompt through `BotPromptBuilder`
    /// with strict stable-first ordering (`cacheOrderedText = stable + volatile`)
    /// so provider prompt caches stay warm across turns while per-turn volatile
    /// sections (skills, MCP servers, memory, status) trail at the end.
    func assembleBotSystemPrompt(base: String, model: LLMModel, bot: BotProfile) -> String {
        var parts: [BotPromptPart] = [
            BotPromptPart(id: "base-system", label: "Base system prompt", text: base)
        ]
        if let capFragment = model.capabilityPromptFragment {
            parts.append(BotPromptPart(id: "model-capabilities", label: "Model capabilities", text: "\n\n" + capFragment))
        }
        if let behaviorFragment = model.agentBehaviorPromptFragment {
            parts.append(BotPromptPart(id: "model-behavior", label: "Model behavior", text: "\n\n" + behaviorFragment))
        }
        // [T-bot-prompt-guidance] OpenBot-parity guidance (asking, grounding,
        // sources, answer format, read_guide pointer, dates/state, GPT context
        // gathering, subagents, unattended routine mode). Stable prefix; gated
        // on the Bot's tool policy, user_ask exposure, run mode and model.
        // The legacy "Current time (approximate)" fragment above stays in the
        // base prompt unchanged so non-bot chats and tests keep their behavior.
        let guidanceRunMode: BotPromptGuidance.RunMode =
            sessionSource == "scheduled" ? .routine : .attended
        parts.append(contentsOf: BotPromptBuilder.guidanceParts(
            runMode: guidanceRunMode,
            canAsk: userAskExposed && !isHelper,
            canDelegate: effectiveSubAgentsToolEnabled && !isHelper,
            readGuideAvailable: !isHelper,
            browserEnabled: effectiveBrowserToolEnabled,
            shellEnabled: effectiveShellToolEnabled,
            modelID: model.id,
            modelProvider: model.provider
        ))
        var availabilityFragment: String? = nil
        if !bot.isPrivate {
            let members = currentRosterMembers()
            let selfMember = members.first(where: { $0.id == bot.id }) ?? Self.rosterMember(for: bot)
            let team = BotPeerRoster.reachablePeers(members, from: selfMember)
            let teamPrompt = bot.isMain
                ? BotPeerRoster.chiefOfStaffPrompt(chiefId: bot.id, bots: members, canDelegate: true)
                : BotPeerRoster.peerRosterPrompt(team)
            parts.append(BotPromptPart(id: "team-rules", label: "Team rules", text: "\n\n" + teamPrompt.rules))
            parts.append(BotPromptPart(id: "roster", label: "Team roster", text: "\n\n" + teamPrompt.roster))
            let availability = BotPeerRoster.teammateAvailabilityPrompt(team)
            if !availability.isEmpty {
                availabilityFragment = "\n\n" + availability
            }
        }
        let allowedSkills = policyBotProfile?.toolPolicy.allowedSkillIds.map { Set($0) }
        if let sid = helperConfig?.parentSessionId ?? sessionId,
           let skillFragment = SkillStore.shared.skillPromptFragment(for: sid, allowedSkillIds: allowedSkills) {
            parts.append(BotPromptPart(id: "skill-instructions", label: "Skill instructions", text: "\n\n" + skillFragment))
        }
        let allowedMCPs = policyBotProfile?.toolPolicy.allowedMCPServerIds.map { Set($0) }
        if let sid = helperConfig?.parentSessionId ?? sessionId,
           let mcpFragment = MCPStore.shared.systemPromptSnippet(for: sid, allowedServerIds: allowedMCPs) {
            parts.append(BotPromptPart(id: "mcp-servers", label: "MCP servers", text: "\n\n" + mcpFragment))
        }
        if effectiveMemoryEnabled {
            if let memoryFragment = Self.loadBotMemoryFragment(botId: bot.id, isPrivate: bot.isPrivate) {
                parts.append(BotPromptPart(id: "memory", label: "Bot memory", text: "\n\n" + memoryFragment))
            }
            if let dailyFragment = Self.loadRecentDailyMemoryFragment(botId: bot.id) {
                parts.append(BotPromptPart(id: "memory", label: "Daily memory", text: "\n\n" + dailyFragment))
            }
        }
        if let availabilityFragment {
            parts.append(BotPromptPart(id: "availability", label: "Team availability", text: availabilityFragment))
        }
        parts.append(BotPromptPart(id: "memory-status", label: "Memory status", text: memoryStatusFragment))
        return BotPromptBuilder.buildSystemPrompt(persona: "", soul: "", parts: parts).cacheOrderedText
    }

    private var botManagementPromptBullets: String {
        guard let bot = activeBotProfile, !isHelper else { return "" }
        let defs = Self.botManagementToolDefinitions(for: bot)
            + Self.botCoordinationToolDefinitions(for: bot)
            + Self.botRoomToolDefinitions(for: bot)
            + Self.botExtraToolDefinitions(for: bot)
        guard !defs.isEmpty else { return "" }
        let bullets = defs.map { "- \($0.name): \($0.description)\n" }.joined()
        return bullets + """
        Routine & proactivity rules:
        - Offer a check-in (`offer_check_in`) only when there is something genuinely worth raising; keep offers spaced out and never spam.
        - Keep `update_plan` steps short and mark exactly one step in progress; leave finished work marked done.
        - `read_bot_findings` reads what other Bots found — use it before asking a Bot again.
        - `recall_earlier_results` searches earlier (compacted) conversation history when you need a detail that fell out of context.
        """ + "\n"
    }
}
