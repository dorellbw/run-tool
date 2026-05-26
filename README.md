# RunTool

A macOS menu bar app for managing long-running dev services — `docker-compose`, `sail`, `npm run dev`, Vite, queue workers, anything you'd otherwise keep in a handful of stale terminal tabs.

Click the menu bar icon to open a popover with start/stop controls, live log tailing, and grouped services. The icon pulses while anything is running and goes idle when everything's stopped.

## Features

- **Start/stop services** with a click, individually or by group
- **Live log tailing** in the popover (ANSI stripped, 500-line ring buffer); optional raw log-file mirror
- **Service groups** with collapsible sections and "Start All / Stop All" per group
- **Auto-start on launch** per service, with optional staggered `startDelay`
- **Stop commands** for services that need a proper shutdown (e.g. `./docker/sail down`)
- **Drag to reorder / regroup** services in the popover
- **Login-shell environment** captured at startup so spawned processes see Homebrew, nvm, mise, etc.
- **`.env` loading** from each service's `cwd`
- **Process-group tracking** so orphaned grandchildren are detected before a service is declared stopped
- **Animated menu bar icon**, beat rate configurable (default 120 BPM)

## Install

Download the latest `RunTool.dmg`, drag `RunTool.app` to `/Applications`, and launch.

Or build from source:

```bash
make install   # build release, bundle, copy to /Applications
```

## Build & run from source

Requires Xcode command-line tools and Swift 5.9+ (macOS 13+).

```bash
swift run              # debug build, run in place
swift build -c release # release build → .build/release/RunTool
make bundle            # wrap release build into RunTool.app (in repo root)
make install           # bundle + install to /Applications
make dmg                # bundle + produce RunTool.dmg
make clean             # nuke .build and the local .app
```

## Configuring services

Services are stored in `~/.run-tool.json`. Add and edit them from the popover UI, or hand-edit the file — new fields default gracefully.

| Field | Type | Notes |
|---|---|---|
| `id` | String | UUID, stable identifier |
| `name` | String | Display name |
| `command` | String | Run command (executed via `/bin/zsh -c`) |
| `stopCommand` | String? | Optional shutdown command (e.g. `./docker/sail down`) |
| `cwd` | String | Working directory |
| `group` | String? | Optional group label for collapsible sections |
| `logFile` | String? | Optional path to mirror raw output (ANSI preserved) |
| `startOnLaunch` | Bool | Auto-start when the app opens |
| `startDelay` | Int | Seconds to wait on batch starts (group "Start All" or `startOnLaunch`); ignored for single-card Start |

### Docker / Laravel Sail

Killing `sail up` with SIGTERM only kills the shell, not the containers (those are owned by the Docker daemon). Set a `stopCommand` like `./docker/sail down` so containers actually stop when you click Stop or quit the app.

## How it works

- The popover is a `WKWebView` loading a single `index.html`; all UI logic lives in JavaScript. Swift ↔ JS via `window.webkit.messageHandlers` and `evaluateJavaScript`.
- Services are spawned with `posix_spawn` and `POSIX_SPAWN_SETPGROUP`, so each becomes its own process-group leader. On stop, SIGTERM is sent to the whole group, followed by SIGKILL after a grace period. A sysctl scan polls for orphaned descendants before declaring the service stopped.
- The login environment is captured once at startup by running `zsh -lic env`, then `.env` files are layered on top per-service at start time.

See [CLAUDE.md](./CLAUDE.md) for full architecture notes, design decisions, and gotchas.

## Planned

- Auto-restart on crash with backoff
- Health checks (port/URL ping)
- Persistent logs across restarts
- Timestamps per log line
- Crash / healthy-startup notifications
- `runtool://` URL scheme for scripting
