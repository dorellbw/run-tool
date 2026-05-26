# RunTool — Presentation Brief

A content outline for a talk/demo on **RunTool**, a tiny macOS menu bar app for
managing long-running local dev services (docker-compose, Laravel Sail, Vite,
workers, etc.). Pipe this file into another Claude session and ask it to turn
each `## Slide N — …` heading into a slide. The bullets are the slide body;
the *Speaker notes* paragraph is what the presenter says aloud.

**Suggested deck length**: 14 slides. ~25 min talk + Q&A, or trim to 10 for a
lightning version (drop slides 7, 11, and 13).

**Audience assumption**: developers comfortable with the terminal and Docker,
some macOS but no AppKit/Swift background required.

---

## Slide 1 — Title

- **RunTool**
- A menu-bar control panel for the services you keep running all day
- Swift + WKWebView, ~1500 lines, single binary

*Speaker notes:* Open with a single screenshot of the menu bar — the small icon
with a "3" badge next to the clock — and the popover spread open below it
showing a few service cards. The point of the title slide is to make the
audience think "oh, that's the thing I've been wanting."

---

## Slide 2 — The problem

- Local dev = a zoo of long-running processes: Docker, Sail, Vite, queue
  workers, ngrok tunnels, log tailers
- Each lives in its own terminal tab; one `Cmd+Q` and you're rebuilding state
- Restarting in the right order is tribal knowledge
- `tmux` / `Procfile` / Overmind exist, but they're terminal-bound

*Speaker notes:* You want to land the audience in the pain before the demo.
Most devs have a "morning ritual" of opening 6 terminal tabs and starting the
same commands. RunTool collapses that to one click — and it survives a laptop
sleep/wake because the processes are owned by a long-running GUI app, not a
shell that might die.

---

## Slide 3 — Live demo (3 minutes)

- Click icon → popover opens with service cards
- Start a service → log streams live in the card
- Group "Start All" — staggered with `startDelay`
- Drag a card into another group
- Quit a service → SIGTERM → 3s grace → SIGKILL → optional `stopCommand`

*Speaker notes:* The demo is the slide. Run it for real if you can — a recorded
gif is the fallback. Make sure to demo a Docker/Sail service so you can show
off the `stopCommand` ("./docker/sail down") tearing down containers when you
click Stop, because that's the killer feature versus just sending SIGTERM to
the parent shell.

---

## Slide 4 — Architecture at a glance

- **Swift host app** (AppKit) — owns processes, status bar, config
- **WKWebView popover** — the entire UI is one `index.html` (HTML/CSS/JS inline)
- **Two-way bridge**:
  - JS → Swift: `window.webkit.messageHandlers.runTool.postMessage({action, …})`
  - Swift → JS: `webView.evaluateJavaScript("functionName(…)")`
- **Config**: `~/.run-tool.json`, hand-editable JSON, decoded with defaults so new fields don't break old configs

*Speaker notes:* The "web UI in a native shell" choice is the single most
opinionated decision in the project. Spend 30 seconds defending it: AppKit
tables, drag-and-drop, and live-updating lists are 10× more code than the same
thing in HTML/CSS/JS, and the popover is small enough that the WKWebView's
memory cost is a non-issue.

---

## Slide 5 — File map

```
Sources/RunTool/
  main.swift                — entry point; .accessory activation (no dock icon)
  AppDelegate.swift         — loads config, auto-starts flagged services
  StatusBarController.swift — NSStatusItem + NSPopover; icon animation
  ServiceConfig.swift       — Codable model
  ConfigStore.swift         — read/write ~/.run-tool.json
  ProcessManager.swift      — ManagedProcess + login env + .env loader
  ProcessHandle.swift       — protocol + PGID scan (sysctl)
  POSIXProcessHandle.swift  — posix_spawn with own PGID
  FoundationProcessHandle.swift — fallback (no own PGID)
  WebViewController.swift   — WKWebView + JS↔Swift bridge
  Logger.swift              — gated debugLog()
  Resources/index.html      — the whole UI
```

*Speaker notes:* About 11 Swift files, plus one HTML file. Mention that the
codebase is deliberately small enough that a developer new to it can read every
file in an hour. The naming is boring on purpose.

---

## Slide 6 — The bridge, in one slide

```js
// JS
post({ action: 'start', id: 'abc-123' });
post({ action: 'addService', name, command, cwd, startOnLaunch, startDelay });
```

```swift
// Swift dispatches on action name
case "start":  pm.start(id: id)
case "stop":   pm.stop(id: id)
case "addService":   /* build ServiceConfig, save, reload */
case "openLogFile":  NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
case "quit":   NSApplication.shared.terminate(nil)
```

- 15 actions total, one switch in `WebViewController.swift`
- Swift→JS calls are plain function names: `init(state)`, `appendLog(id, line)`, `updateStatus(id, running)`, `setLog(id, lines)`, `setPrefs(bpm, anim, version)`

*Speaker notes:* This is the contract. Once people grok this, they understand
how to add a new feature: pick a name, add a JS caller, add a Swift switch
case. That's the whole extension model.

---

## Slide 7 — Process lifecycle: starting

- `posix_spawn(/bin/zsh, ["-c", command])` — never `Process()` for real services
- `POSIX_SPAWN_SETPGROUP` makes the child its own process group leader (`PGID == PID`)
- Output via `Pipe` + `readabilityHandler`, ANSI-stripped, 500-line ring buffer, streamed to the WebView
- Environment = **login shell env** (captured once via `zsh -lic env`) merged with `<cwd>/.env` (service vars win)

*Speaker notes:* The login-env capture is the unsung hero. Without it, anything
installed by Homebrew, nvm, mise, or asdf is invisible to spawned processes —
because GUI apps don't get a login shell. Running `zsh -lic env` once at
startup, parsing the output, and using that as the base environment for every
spawn is the simplest fix that actually works.

---

## Slide 8 — Process lifecycle: stopping (the interesting half)

**Manual stop (button)**:
1. `kill(-pgid, SIGTERM)` to entire process group
2. `+3s` later: `kill(-pgid, SIGKILL)`
3. `stopCommand` (e.g. `./docker/sail down`) runs **async** on a background thread

**App quit**:
- All services stop in parallel via `DispatchGroup`
- Each: SIGTERM → 0.5s sleep → SIGKILL → stop command **synchronously**
- `group.wait()` blocks `applicationWillTerminate` until everything's down

*Speaker notes:* Why kill the whole **group**? Because `sail up` is a shell
that forks docker-compose which forks containerd which forks… you get the
idea. SIGTERM on the direct child kills only the shell; the daemon-managed
containers keep running. The PGID is the universal handle.

Why `stopCommand`? Because Docker containers aren't process descendants of
your shell at all — they're owned by the Docker daemon. The only honest way
to stop them is `docker compose down`.

---

## Slide 9 — Tracking orphans you can't reach

- When the direct child exits, descendants get re-parented to **launchd** — `waitpid` will never see them again
- But their **PGID is preserved** across re-parenting
- `hasLivingDescendants(pgid:)` does a `sysctl(KERN_PROC_ALL)` scan and checks `kp_eproc.e_pgid`
- Poll every 1s until the group is empty, then declare "stopped"

*Speaker notes:* This is the part of the code I'm proudest of. The textbook
advice ("just call waitpid") doesn't work once a daemon double-forks. PGID
plus a sysctl scan gives you a stable handle that survives anything except an
explicit `setpgid` call by the child. Show the 8-line `hasLivingDescendants`
function on screen — it's almost embarrassingly short for what it does.

---

## Slide 10 — Status bar polish

- Two icon frames swap on a timer to "beat" while services run
- BPM is user-configurable (slider in the popover), default 120, persisted to UserDefaults
- Animation can be disabled entirely; when off and no services run, a separate "idle" icon is shown
- Running count appears next to the icon as `" 3"` — `NSStatusItem.variableLength` resizes automatically
- All driven by `NotificationCenter` — `runToolStatusChanged`, `runToolBPMChanged`, `runToolAnimChanged`

*Speaker notes:* This is the "delight" slide. The animated icon is pure
whimsy, but it's also a glanceable status: at a glance you know whether
*anything* is up. Keep it short — the audience will mostly want to see the
icon pulsing, not hear about Notification names.

---

## Slide 11 — Drag-and-drop reordering

- Cards reorder within their group, **or** can be dropped onto a group header to change group
- JS computes the final order + group-assignment, sends one `reorderServices` action with the full list
- Swift saves the list atomically — no per-move IPC
- Same code path used for keyboard reorders if you add them later

*Speaker notes:* The "send the whole final state in one message" pattern is
worth highlighting. It avoids race conditions between drag events and config
writes, and the JSON payload is small enough that there's zero perf cost.

---

## Slide 12 — Gotchas worth knowing

- **WKWebView eats Cmd+A/C/V/X/Z by default** — fixed by an `EditableWebView` subclass that overrides `performKeyEquivalent`
- **`.accessory` apps don't steal focus** on popover open — call `NSApp.activate(ignoringOtherApps: true)` so text fields are typeable
- **`window.confirm()` is silently false** in WKWebView — implement `WKUIDelegate.runJavaScriptConfirmPanel…` to show an NSAlert
- **`isTemplate = true`** requires a *transparent* PNG, or dark-mode users see a white square
- **`Bundle.module.resourceURL`** already resolves to the `Resources/` subdirectory — don't append it again
- **Web content crash recovery**: `webViewWebContentProcessDidTerminate` reloads `index.html` so the popover self-heals

*Speaker notes:* This is the "I wish someone had told me" slide. Each gotcha
is a half-day of debugging compressed to one bullet. Read them in the voice of
a tired colleague venting at lunch.

---

## Slide 13 — Build & ship

```bash
swift run               # debug, run in place
swift build -c release  # release binary
make bundle             # build + wrap in RunTool.app
make install            # bundle + copy to /Applications
make dmg                # build + bundle + sign-less DMG with custom icon
```

- Swift Package Manager target, `macOS .v13` floor
- Resources copied verbatim via `.copy("Resources")` in `Package.swift`
- DMG: AppleScript sets the volume icon to `AppIcon.icns`

*Speaker notes:* Brief — the audience doesn't need to memorize the Makefile.
The point is "it's just SPM" — no Xcode project, no provisioning profiles, no
notarization step in the dev loop. You can hand someone the repo and they're
running in 30 seconds.

---

## Slide 14 — What's next

- **Auto-restart on crash** with backoff (per-service toggle)
- **Health checks** — ping a port or URL instead of trusting process state
- **Persist logs** across app restarts
- **Per-line timestamps** in the log view
- **System notifications** on crash or healthy startup
- **URL scheme** (`runtool://start/<name>`) for Alfred / scripting

*Speaker notes:* End on momentum — there's a roadmap, the project isn't done.
If anyone in the audience pings on a feature, that's a free contributor.
Mention that the repo is small enough that anyone watching could ship one of
these themselves in an afternoon.

---

## Appendix: facts the deck-builder might want

**Config file**: `~/.run-tool.json`, JSON, hand-editable.

**ServiceConfig fields**: `id` (UUID), `name`, `command`, `cwd`, `group?`,
`logFile?`, `stopCommand?`, `startOnLaunch`, `startDelay` (seconds, batch-start only).

**JS → Swift actions**: `ready`, `start`, `stop`, `getLog`, `addService`,
`updateService`, `reorderServices`, `startGroup`, `stopGroup`, `deleteService`,
`openLogFile`, `setDebug`, `setBPM`, `setAnim`, `quit`.

**Swift → JS calls**: `init(state)`, `appendLog(id, line)`, `updateStatus(id, running)`,
`setLog(id, lines)`, `setPrefs(bpm, animEnabled, version)`.

**Notifications**: `runToolStatusChanged`, `runToolBPMChanged`, `runToolAnimChanged`.

**Popover**: 400×520, `.transient`, global `NSEvent` monitor closes it on outside click.

**Log buffer**: 500 lines per service, ANSI-stripped, optional mirror to `logFile`.

**Default BPM**: 120; persisted to UserDefaults key `"bpm"` (debounced 0.5s).
Animation toggle persisted to `"animEnabled"`.

**Build version**: `0.1.0` (with `-debug` suffix on debug builds), shown in the popover footer.
