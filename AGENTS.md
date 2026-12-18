# DS4 Control agent notes

## Purpose

A macOS **menu-bar control pane** for **DeepSeek V4** running locally on Apple Silicon via
[antirez/ds4](https://github.com/antirez/ds4). It launches, supervises, and monitors a local
`ds4-server` child process; lets you pick **V4 Pro** (0813), **V4.1 Flash 1214**, or **V4 Flash** (0731);
downloads GGUF weights; shows live unified-memory / GPU / CPU / power widgets; provides a built-in
chat; and can open a coding agent (pi or claude) in Terminal pointed at the local server.

It does **no embedded inference** — all inference is delegated to `ds4-server`. This app only
supervises that process and surfaces system metrics + a chat/agent front end.

## DeepSeek V4 release maintenance

The app pins the official Flash 0731, V4.1 Flash 1214, and Pro 0813 GGUF generations. Pro 0813's Hub LFS
metadata reports exactly 464,627,334,560 bytes — the same byte size as the preview file but a
different content hash — and this value is baked into `Quant.ggufBytes`. V4.1 Flash's exact totals,
part sizes, and SHA-256 digests live in `Quant` (`ggufBytes`, `downloadParts`, `sha256`); its
resident main-weight byte counts subtract the 202,758,032,400 B of disk-only Engram tables that
ds4 `munmap`s at load.

`external/ds4` is the upstream [antirez/ds4](https://github.com/antirez/ds4) submodule, pinned to
commit `a1012463383a09c6d11f8164218e0ee45e267acf`. THINK_MAX is applied on top via
`patches/ds4-think-max.patch` (`scripts/apply-ds4-patches.sh`) because upstream still emits the
official 0731/0813 **high** prefix for `reasoning_effort: max` (antirez/ds4#635); it still applies
at this pin and remains 0731/Pro-only (V4.1 uses numeric reasoning effort and is unaffected). The
script also applies `patches/ds4-v41-1214-download.patch`, which points the bundled CLI
`download_model.sh` at the same 1214 Q2/MXFP4 artifacts as the app's native downloader. The
Metal context-allocation formula, shared graph workspace, per-session graph allocations, and
persistent backend-scratch bounds are rechecked against this revision before retaining the
0731/Pro `Feasibility` path and memory tiers.
V4.1 has its own estimator (`ds41_graph_bytes` / `ds41_memory_admit_for_host`), mirrored as
`ds41GraphBytes` + `v41FixedWiredMB` in `Feasibility.swift`, with `ds41NonRoutedBytes` and the two
`ds41Q*PrefillHeadroomBytes` constants derived from the quant recipe and verified against
`external/ds4` source. The V4.1 graph header uses `sizeof(struct ds41_graph) == 51,192`, the exact
non-routed tensor spans total 10,060,841,408 B, and admission enforces ds4's host 7/8 budget
alongside the live wired limit. 1214 Q2 is one GGUF; MXFP4 has nine standard GGUF shards, pinned
to Hub revision `d87feb39c0e0011be15f59f6c0b528b6f796f313`. The 1214 checkpoint keeps the prior
V4.1 config, tensor names, tokenizer, and Engram layout, so the pinned runtime needs no
1214-specific change (upstream's 1214 commit only extends the converter metadata table). The
native assembler parses and
rewrites their headers, metadata, and tensor offsets; never concatenate standard shards. A
shard can be reclaimed only after its tensors and assembly checkpoint are durable. Resumable
incremental assembly peaks around 562 GiB plus a 1 GiB margin and produces a 467 GiB file; no
Python is needed. If a future ds4 bump changes any allocator or shape assumption, re-verify
`Feasibility.swift` and the feasibility/variant/downloader/assembler tests before release.

1214 Q2/MXFP4 keep the 96/256 GiB minimum tiers and use ~152/~278 GiB resident main weights,
respectively (341/467 GiB on disk). New V4.1 preferences default to MXFP4 on ≥512 GiB and Q2
below it; a stored `q4` becomes `mxfp4` once while a stored `q2` and every other preference are
preserved. New disk-KV directories include the 1214 generation and quant. The 1017 Q2/MXFP4
weights, their nine transport shards, exact associated sidecars/locks, and the
`kv-flash-41-1017*` caches are offered for cleanup behind a native confirmation listing
paths/space with Cancel as default, together with the older pre-1017 artifacts and `kv-flash-41`.
The 1214 dismissal key is independent of previous migrations; Not now hides its banner but
Settings retains cleanup.
Delete only the confirmed snapshot while idle/error with no child/adopted process or download
live, recheck immediately before deletion, refuse symlink escapes, and retain partial failures
for retry. MXFP4 cleanup acquires the 1017 assembly lock and never unlinks its lock file; a
confirmed path or directory descendant that changes while the dialog is open requires a fresh
review. The confirmation
also warns about independent ds4 servers and memory harnesses. Never glob-delete unrelated HF
incomplete files.

When bumping ds4, re-read the GA files' exact byte sizes into `Quant.ggufBytes` (and part sizes /
digests into `downloadParts`), verify the Metal context-allocation formulas against that ds4
revision, and refresh the feasibility/variant tests and documented memory tiers. Do not carry
allocator assumptions across a revision that changed them.

## Stack

- SwiftPM executable target `DS4Control` (Swift 6 mode, macOS 14+). `swift-tools-version: 6.3`.
- SwiftUI menu-bar app (`MenuBarExtra`, LSUIElement/`.accessory` — no dock icon or window until
  you click the menu-bar item). Links `IOKit` + private `IOReport` for power/frequency metrics.
- `ds4` lives as a git submodule at `external/ds4` (provides the `ds4-server` binary).

## Dev workflow

From the repo root (`/Users/luke/dev26/ds4_workspace/ds4-control`):

```bash
swift build          # build
swift test           # run all tests (authoritative — trust the compiler over SourceKit squiggles)
bash scripts/apply-ds4-patches.sh && make -C external/ds4 -j ds4-server
DS4_DIR="$PWD/external/ds4" .build/debug/DS4Control     # run the dev app
```

`DS4_DIR` points the app at the bundled submodule so Start can spawn `ds4-server`. It's a menu-bar
app — after launch, find its icon in the macOS menu bar; the popup's gear/chat/terminal icons open
Settings, the chat window, and the agent launcher.

Detached run used in agent sessions (survives the shell, logs to a file):
```bash
pkill -f '.build/debug/DS4Control'
DS4_DIR="$PWD/external/ds4" nohup ./.build/debug/DS4Control >/tmp/ds4control-dev.log 2>&1 &
disown
```

- `scripts/flash-mem-harness.sh` — manual harness that boots the real Flash 0731 model at various
  context sizes and samples resident memory (NOT part of `swift test`; loads ~81 GB).
- `scripts/flash41-mem-harness.sh` — the V4.1 1214 equivalent. Select `DS41_QUANT=q2|mxfp4`
  and `DS41_MODE=streaming|resident` (defaults q2/streaming), always `--power 100`; set
  `DS41_LIMIT_GIB` to the machine's RAM (default 128). Cross-checks ds4's `ds4: memory:` plan
  against the `Feasibility` mirror; Engram stays on disk. Optional `DS41_PROMPT_TOKENS=64`
  and `DS41_SKIP_CONTROL=1` provide a short smoke run, which does not validate the long-context
  frontier. Unit/source tests do not constitute a real 1214 hardware validation.
- CI: `.github/workflows/ci.yml` (build + test, bundles ds4), `release.yml` (tag-triggered
  Developer ID signed + notarized release).

## Architecture

Entry point `DS4ControlApp.swift` (`@main`) builds one `AppState`, one `SupervisorService`, one
`MetricsManager`, one `ChatViewModel`, and wires them into the `MenuBarExtra` + windows.

| Area | Files | Role |
|---|---|---|
| State | `AppState.swift` | Persisted user prefs (port, ctxOverride, variant, flashQuant, flash41Quant, kvDiskCache, thinkingMode, concurrentSessions). Pattern: `@Published var X { didSet { d.set(X, forKey:) } }` + read-back in `init`. |
| Supervisor | `Services/SupervisorService.swift`, `ProcessRunner.swift`, `ReadinessMatcher.swift`, `HFDownloader.swift`, `ChunkFetcher.swift`, `ChunkBitmap.swift`, `DownloadProbe.swift`, `GGUFJoiner.swift`, `GGUFShardAssembler.swift`, `GGUFShardDownload.swift`, `Flash41LegacyStorage.swift` | Spawns/monitors `ds4-server` (stderr readiness, health poll, graceful stop, crash detect); downloads GGUF weights with a native parallel chunked downloader (offset writes + an on-disk bitmap sidecar for resume-across-restarts); verifies SHA-256, assembles standard 1214 MXFP4 shards natively, and owns the quant-specific disk-KV cache dirs; scopes legacy V4.1 cleanup to confirmed exact paths. |
| Models | `Model/Variant.swift`, `Feasibility.swift`, `ServerState.swift` | `Variant` (pro/flash/flash41: layers, exact GGUF sizes, ctxCeiling, modelId, quants) and `QuantSelection` (resolved variant+quant). `Feasibility` mirrors the pinned ds4 Metal context allocator for the RAM/wired-limit gate, plus the separate V4.1 `ds41GraphBytes`/`v41FixedWiredMB` path; owns `defaultCtx`, `defaultFlashQuant`, `defaultFlash41Quant`, and the `thinkMax` threshold (393,216; 0731/Pro only). |
| Metrics | `Metrics/*` | IOReport/IOKit sampling (memory/GPU/CPU/power) on a 2 s timer; `MetricsManager` + per-collector files + `SparklineView` history. |
| Chat | `Services/ChatService.swift`, `ChatSSEParser.swift`, `ViewModels/ChatViewModel.swift`, `Views/ChatView.swift`, `MarkdownText.swift` | Streams `ds4-server` `/v1/chat/completions` (SSE). `content` → answer, `reasoning_content` → a collapsible "thinking" section. `MarkdownText` is a selectable NSTextView markdown renderer + light LaTeX cleanup. |
| Agent launcher | `Services/AgentLauncher.swift` | Generates a wrapper shell script + `osascript` to open Terminal running pi/claude against the local server (Max-Think prompt, env vars, bundled pi `models.json`). |
| Views | `Views/PopupView.swift`, `SettingsView.swift`, `ModelRowView.swift`, `MetricCardView.swift` | Menu-bar popup (model selector + metric cards + gear/chat/terminal icons), Settings, feasibility row. |
| Misc | `Paths.swift`, `WindowChrome.swift` | App-support dirs (gguf, pi-agent); accessory↔regular window switching for proper chat/settings windows. |

<!-- headroom:rtk-instructions -->
# RTK (Rust Token Killer) - Token-Optimized Commands

When running shell commands, **always prefix with `rtk`**. This reduces context
usage by 60-90% with zero behavior change. If rtk has no filter for a command,
it passes through unchanged — so it is always safe to use.

## Key Commands
```bash
# Git (59-80% savings)
rtk git status          rtk git diff            rtk git log

# Files & Search (60-75% savings)
rtk ls <path>           rtk read <file>         rtk grep <pattern>
rtk find <pattern>      rtk diff <file>

# Test (90-99% savings) — shows failures only
rtk pytest tests/       rtk cargo test          rtk test <cmd>

# Build & Lint (80-90% savings) — shows errors only
rtk tsc                 rtk lint                rtk cargo build
rtk prettier --check    rtk mypy                rtk ruff check

# Analysis (70-90% savings)
rtk err <cmd>           rtk log <file>          rtk json <file>
rtk summary <cmd>       rtk deps                rtk env

# GitHub (26-87% savings)
rtk gh pr view <n>      rtk gh run list         rtk gh issue list

# Infrastructure (85% savings)
rtk docker ps           rtk kubectl get         rtk docker logs <c>

# Package managers (70-90% savings)
rtk pip list            rtk pnpm install        rtk npm run <script>
```

## Rules
- In command chains, prefix each segment: `rtk git add . && rtk git commit -m "msg"`
- For debugging, use raw command without rtk prefix
- `rtk proxy <cmd>` runs command without filtering but tracks usage
<!-- /headroom:rtk-instructions -->
