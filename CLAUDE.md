# run-tool

A macOS menu bar app for managing long-running dev services (docker-compose, sail, etc.). Click the icon to open a popover with start/stop controls, live log tailing, and service groups.

## Building & running

```bash
swift run              # debug build, run in place
swift build -c release # release build
make bundle            # build + wrap in RunTool.app
make install           # bundle + copy to /Applications
```

The binary lands in `.build/debug/RunTool` or `.build/release/RunTool`.

## Architecture

```
Sources/RunTool/
  main.swift               — entry point; sets activation policy to .accessory (no dock icon)
  AppDelegate.swift        — loads config, starts ProcessManager, auto-starts flagged services
  StatusBarController.swift — NSStatusItem + NSPopover; icon animation; BPM/anim observers
  ServiceConfig.swift      — Codable model; one entry per service
  ConfigStore.swift        — reads/writes ~/.run-tool.json
  ProcessManager.swift     — owns ManagedProcess instances; singleton; login env capture; .env loader
  ProcessHandle.swift      — protocol + hasLivingDescendants(pgid:) PGID scanner
  POSIXProcessHandle.swift — posix_spawn-based handle; POSIX_SPAWN_SETPGROUP for own PGID
  FoundationProcessHandle.swift — Foundation.Process wrapper; fallback/reference; no own PGID
  WebViewController.swift  — NSViewController with WKWebView; JS↔Swift bridge
  Logger.swift             — debugLog() gate; toggled from the UI
  Resources/
    index.html             — the entire popover UI (HTML/CSS/JS, all inline)
    app_icon_18.png        — 1x menu bar icon (primary frame)
    app_icon_36.png        — 2x (Retina) menu bar icon (primary frame)
    app_icon_18_alt.png    — 1x menu bar icon (alternate animation frame)
    app_icon_36_alt.png    — 2x menu bar icon (alternate animation frame)
    idle_18.png / idle_36.png — idle-state icon variant (no services running)
    AppIcon.icns           — .app bundle icon
    flatten.swift          — build-time CLI: composites icon onto squircle background PNG
```

**UI layer**: The popover is a `WKWebView` loading `index.html` via `loadHTMLString`. All UI logic lives in JavaScript. Swift and JS communicate via:
- JS → Swift: `window.webkit.messageHandlers.runTool.postMessage({action, ...})`
- Swift → JS: `webView.evaluateJavaScript("functionName(...)")`

**Process lifecycle**: `AppDelegate` calls `ProcessManager.shared.load(configs:)` at launch, which creates a `ManagedProcess` per service. Starting a service spawns `/bin/zsh -c <command>` via `posix_spawn` (`POSIXProcessHandle`). Output is read via `Pipe` + `readabilityHandler`, ANSI-stripped, buffered in a 500-line ring buffer, and streamed to the WebView.

**Delayed start**: `ManagedProcess.scheduleStart()` honours `config.startDelay` via a cancellable `DispatchWorkItem`. Used by batch-start paths (`startGroup`, launch auto-start). A single-card Start button still calls `start()` directly so it fires immediately. `stop()` / `stopSync()` cancel any pending start, so stopping mid-wait works as expected.

**Process group tracking**: `POSIXProcessHandle` uses `POSIX_SPAWN_SETPGROUP` so the child becomes its own process group leader (PGID = PID). When the direct child exits, `waitForProcessGroup(pgid:)` uses `hasLivingDescendants(pgid:)` — a sysctl scan over all processes — to detect orphaned grandchildren still running in the group. It polls every second until the group is clear before declaring the service stopped. `FoundationProcessHandle` doesn't get its own PGID so this tracking is unreliable there; prefer `POSIXProcessHandle` for services that fork to background.

**`.env` loading**: At start (and stop command) time, `loadDotEnv(cwd:)` looks for `<cwd>/.env` and parses it into a `[String: String]`. Those vars are merged on top of `loginEnvironment` (service vars win on conflicts). No `.env` file is silently ignored.

**Login environment**: `loginEnvironment` is captured once at startup by running `zsh -lic env`, so spawned processes inherit Homebrew, nvm, mise, and anything else sourced in `.zshrc`. stderr is suppressed to discard compdef/tput noise.

**Status count**: `ManagedProcess` posts `Notification.Name.runToolStatusChanged` on every start/stop. `StatusBarController` observes this and updates `button.title` with the running count.

**Animated icon**: When any service is running, `StatusBarController` flips between the primary (`app_icon_*`) and alternate (`app_icon_*_alt`) frames on a repeating `Timer`. The beat rate defaults to 120 BPM and is configurable. When no services are running, the timer stops and the icon resets to the primary frame. Two notifications drive this:
- `runToolBPMChanged` (userInfo: `["bpm": Double]`) — restarts the timer at the new rate
- `runToolAnimChanged` (userInfo: `["enabled": Bool]`) — toggles animation on/off

## JS → Swift actions

| Action | Payload keys | Effect |
|---|---|---|
| `ready` | — | Swift sends initial state via `init(json)` |
| `start` | `id` | Start service |
| `stop` | `id` | Stop service |
| `getLog` | `id` | Swift calls `setLog(id, lines[])` |
| `addService` | `name, command, cwd, group?, logFile?, stopCommand?, startOnLaunch, startDelay` | Add + save |
| `updateService` | `id, name, command, cwd, group?, logFile?, stopCommand?, startOnLaunch, startDelay` | Update + save |
| `reorderServices` | `services: [{id, group}]` | Reorder + reassign groups + save |
| `startGroup` | `group` | Start all services in group |
| `stopGroup` | `group` | Stop all services in group |
| `deleteService` | `id` | Stop + remove + save |
| `openLogFile` | `id` | Open `logFile` path in default app via NSWorkspace |
| `setDebug` | `enabled` | Toggle `debugLoggingEnabled` |
| `setBPM` | `bpm` | Post `runToolBPMChanged`; adjusts icon animation rate |
| `setAnim` | `enabled` | Post `runToolAnimChanged`; toggle icon animation |
| `quit` | — | `NSApplication.shared.terminate(nil)` |

## ServiceConfig fields

| Field | Type | Notes |
|---|---|---|
| `id` | String | UUID, stable identifier |
| `name` | String | Display name |
| `command` | String | Run command |
| `stopCommand` | String? | Run on Stop/quit (e.g. `./docker/sail down`) |
| `cwd` | String | Working directory |
| `group` | String? | Groups services into collapsible sections |
| `logFile` | String? | Path to stream raw output (ANSI preserved) |
| `startOnLaunch` | Bool | Auto-start when app opens |
| `startDelay` | Int | Seconds to wait before starting on batch starts (group "Start All" + `startOnLaunch`). Single-card Start ignores it. |

Config lives at `~/.run-tool.json`. Safe to hand-edit; new fields default gracefully via the custom `init(from:)` decoder.

## Key design decisions & gotchas

**Bundle resources**: SPM puts resources at `Bundle.module.resourceURL/index.html` (not `.../Resources/index.html`). `resourceURL` already resolves to the `Resources/` subdirectory inside the bundle. Double-appending `Resources/` causes a silent load failure. Use `Bundle.module.resourceURL ?? Bundle.module.bundleURL` then append `index.html` directly.

**Template icons**: `img.isTemplate = true` makes macOS auto-invert the icon for light/dark mode. Requires the PNG to have a transparent background — white-background PNGs will look broken in dark mode.

**Docker/sail stop**: Killing `sail up` via SIGTERM only kills the shell, not the Docker containers (they're managed by the daemon). Always set a stop command (e.g. `./docker/sail down`). The `exec` prefix (`exec ./docker/sail up`) makes SIGTERM hit docker-compose directly but still won't stop containers — stop command is the right solution.

**Stop command blocking**: During a manual stop (button click), SIGTERM is sent to the entire process group, followed by SIGKILL after 3 seconds; the stop command runs async on a background thread so the UI doesn't hang. During app quit (`stopAll()`), all services are stopped in parallel via `DispatchGroup` + background threads, each calling `stopSync()` (SIGTERM → 0.5s sleep → SIGKILL + stop command synchronously), then `group.wait()` blocks until all are done before the process exits.

**Key equivalents in WKWebView**: Cmd+A/C/V/X/Z don't work by default in an embedded WKWebView. Fixed via `EditableWebView`, a `WKWebView` subclass that overrides `performKeyEquivalent` to forward standard edit selectors.

**Popover keyboard focus**: Menu bar apps use `.accessory` activation policy and don't steal keyboard focus automatically. `NSApp.activate(ignoringOtherApps: true)` is called on popover open so text fields are immediately typeable.

**Group drag-and-drop**: Dropping a card onto a group header moves it into that group (group assignment + append to end). Dropping onto another card inserts before/after based on cursor position. Both paths call `post({action: 'reorderServices', services: [{id, group}]})` which Swift saves atomically.

**`window.confirm`**: `WKUIDelegate` handles JavaScript `confirm()` dialogs natively by presenting an `NSAlert` with OK/Cancel buttons, since WKWebView doesn't show them by default.

**WebView crash recovery**: `webViewWebContentProcessDidTerminate` reloads `index.html` if the WKWebView content process crashes, so the popover self-heals without restarting the app.

**Debug logging**: All `print` calls are gated behind `debugLog()` in `Logger.swift`. The `⌥` button in the header toggles `debugLoggingEnabled`. Also routes `console.log` from JS to Swift's print via a second message handler (`log`).

**Popover sizing & dismissal**: Fixed 400×520, `.transient` behaviour. A global `NSEvent` monitor (`addGlobalMonitorForEvents` for left/right mouse-down) closes the popover on any outside click — `.transient` alone misses clicks in some apps.

**Build version**: `buildVersion = "0.1.0"` in `main.swift` is sent to JS via `setPrefs(bpm, animEnabled, version)` and shown in the popover footer. Debug builds append `-debug` to the string.

**UserDefaults keys**: `"bpm"` (Double, default 120; writes are debounced 0.5s via a cancellable `DispatchWorkItem`) and `"animEnabled"` (Bool, default true). Read at `StatusBarController` init and on `sendInitialState`.

**PGID poll cadence**: `pollProcessGroup(pgid:)` re-checks `hasLivingDescendants` every **1 second** off the main thread until the group is empty. Each `start()` increments a `generation` counter; in-flight callbacks self-discard if their generation is stale, so a quick stop→start during the poll doesn't double-emit "stopped".

**Defensive stop-command cleanup**: `runStopCommand` waits for the stop command to exit (`waitpid`), then does `kill(-h.pgid, SIGKILL)` on its process group to clean up any descendants the stop command itself spawned and orphaned.

## Planned / future work

- **Auto-restart on crash** with backoff (per-service toggle)
- **Health checks** — ping a port/URL instead of relying on process state
- **Persist logs** across app restarts
- **Timestamps** per log line
- **Notifications** on crash or healthy startup
- **URL scheme** (`runtool://start/<name>`) for scripting/Alfred
