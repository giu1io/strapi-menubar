# Strapi Menu Bar

> [!WARNING]
> This project has been **fully vibe coded** — I have not looked at any of the source code. Use it at your own risk.

A macOS menu bar app that shows every **running Strapi instance** on your system — the folder it's serving, the port it actually bound, how long it's been up and what it's doing right now. Click an instance to open its project in your IDE, hit the globe to open its admin panel, or stop it from the panel.

Built as a SwiftUI `MenuBarExtra` app (macOS 13+) using Swift Package Manager, so it runs with a single `swift run StrapiMenuBar` — no Xcode project needed.

![The Strapi Menu Bar panel listing three running instances with their ports, project kind badges, uptime, CPU and memory, an admin-panel button per row, and one instance mid-shutdown](docs/screenshot.png)

## Requirements

- macOS 13 (Ventura) or newer
- Swift toolchain (Xcode or the Command Line Tools: `xcode-select --install`)
- `ps` and `lsof` on your PATH (both ship with macOS)

## Build & run

```bash
cd strapi-menubar
swift run StrapiMenuBar
```

The target name is required: the package ships two executables (the app and the demo build below), so a bare `swift run` is ambiguous.

The app has **no Dock icon** — look for the cylinder icon in the menu bar (top right), filled when instances are running and hollow when none are. To stop it, use **Quit** from the panel, or Ctrl-C in the terminal you launched it from.

```bash
swift build -c release        # release binary at .build/release/StrapiMenuBar
swift run StrapiMenuBarDemo   # the UI with fixed sample data, for screenshots
swift test                    # the unit tests
```

## Packaging a release

`scripts/release.sh` builds a universal (arm64 + x86_64) `.app`, signs it with a
Developer ID certificate and hardened runtime, notarizes it, staples the ticket,
and produces a `.dmg` under `dist/`. `scripts/publish-release.sh` wraps that into
one command that also tags, pushes and creates the GitHub release. Once installed,
the app updates itself via [Sparkle](https://sparkle-project.org).

For a quick unsigned local build (won't open on other Macs):

```bash
scripts/release.sh
open dist/StrapiMenuBar.app
```

Signing, notarization and the full release flow are documented in
[RELEASING.md](RELEASING.md).

## Using it

1. Click the menu bar icon, then **Settings**.
2. **Add folder…** and pick the folders your Strapi projects live in (you can select several at once).
3. Set each folder's **depth** — how far below it an instance may run and still be listed:
   - `this folder only` (0) — only a project sitting directly in that folder
   - `1 level deep` — `~/projects/my-app`
   - `3 levels deep` — `~/test-projects/strapi-releases/5.52.0/app-yarn`

   Depth is a pure path comparison against each process's working directory, so raising it costs nothing — it never walks your filesystem (which matters when every project carries a `node_modules`).
4. Set your **Preferred IDE** command, using `{path}` for the project folder:
   `code {path}` · `cursor {path}` · `idea {path}` · `open -a "Sublime Text" {path}`
   If `{path}` is omitted the path is appended. If the launcher isn't found, the app reveals the folder in Finder instead.
5. Optionally adjust the **refresh interval** (2–60s) and whether stopping an instance **asks first**.

Each instance row shows:

- **Name** — the project folder, with the **port** it actually bound next to it.
- **`monorepo` / `app` tag** — whether it's a Strapi monorepo checkout or a generated project.
- **Location · uptime · CPU · memory** underneath. For a monorepo instance launched from a subfolder, the location is that subfolder (`examples/getstarted`) rather than a repeat of the name.
- **Globe button** — opens `http://localhost:<port>/admin`.
- **Stop button** — terminates the instance (see below).
- **Click the row** — opens the project in your IDE.

## How each feature works

Everything comes from **two batched shell calls per refresh** (`ps -A` once, `lsof` once) plus one batched `lsof` for working directories. There is no per-process shelling out and no CPU-sampling loop, so a short refresh interval stays cheap.

### One row per instance, not four

Strapi's CLI forks a child so it can reload on file changes, so a single logical instance is really a small tree:

```
yarn develop                    ← launcher (not always present)
 └─ strapi.js develop           ← root: usually holds the port
     └─ strapi.js develop       ← forked child: does the work
         └─ esbuild --service   ← build helpers
```

The app builds the process tree in memory and keeps only the **root** Strapi process — a Strapi process whose parent is also Strapi is the reload child and belongs to its parent's row. Port, CPU and memory for the whole tree are attributed to that root.

### Detection is anchored on the script path

A running Strapi project's process tree is full of near-misses that all contain the substring `strapi` via their path: the `yarn develop` launcher, `nx` daemons and plugin workers under `…/my-strapi-app/node_modules/nx/…`, and `esbuild --service` helpers. Matching on "contains strapi" would turn each into a bogus row.

Instead the app looks for a genuine CLI **entry point** among the command's arguments — `node_modules/.bin/strapi`, `@strapi/strapi/bin.js`, or `packages/core/strapi/bin/strapi.js` — and then requires the next argument to be `develop` or `start`. That last check also excludes one-shot commands (`strapi build`, `strapi ts:generate-types`) which would otherwise flicker in and out of the list. `packages/core/strapi/bin/` outside `node_modules` is what distinguishes a **monorepo** run from an **app** run.

### The port is read, never assumed

Ports come from `lsof -iTCP -sTCP:LISTEN`, checked across the instance's whole tree. This matters more than it sounds: run two instances at once and the second one takes 1338, 1360, or whatever is free — assuming 1337 would send you to the wrong admin panel. A process can also hold the same port on several file descriptors, so the first port seen per pid wins. When no port can be resolved the row simply omits it, and the admin button hides.

### CPU is a live delta, not `ps`'s lifetime average

`ps -o pcpu` reports the average over the process's **entire life**, so a dev server that has been up for hours reads ~0% no matter what it's doing. Measured on a real instance, 40 concurrent admin requests moved `pcpu` from 0.0% to 0.1% — useless as a "is this busy" signal.

So the app reads the **cumulative CPU time** (`ps -o time`) instead and divides the change by the wall-clock gap between scans, which is genuine instantaneous load — the same 40 requests showed **5%** this way, with an untouched instance alongside at 0%. It needs no extra call, since that column is already in the one `ps` invocation. On the very first scan there is no baseline, so CPU is shown as absent rather than a fabricated `0%`; a recycled pid whose counter jumps backwards is dropped rather than reported as negative. Values above 100% are left unclamped, since a saturating rebuild genuinely uses more than one core.

### Project root vs working directory

The row click opens the **project root**, found by walking up from the process's working directory: a `.git` directory wins outright, otherwise the nearest `package.json`. For a monorepo instance launched from `examples/getstarted` that lands on the whole checkout, which is what you want to open — while the row's caption still shows `examples/getstarted` so you know which app is being served.

Working directories come from `lsof -d cwd`, which is the only way to read another process's cwd on macOS without elevated privileges. An instance whose cwd can't be read is skipped rather than guessed at.

### Stopping an instance

**SIGTERM to the whole tree, escalating to SIGKILL after 3s** if anything survives, then a re-scan so the row disappears immediately.

Two deliberate choices here:

- **The enumerated tree, not the process group.** Signalling only the root leaves the forked child holding the TCP port, so the port stays bound and your next `develop` silently picks a different one. The obvious fix — `killpg` — is *wrong*: a server started from a terminal shares that shell's process group, so killing the group can take down your shell (and, under `swift run`, the app itself).
- **Children before the root.** Killing the root first can make the reload supervisor reap and respawn its child, so the instance appears to survive the stop.

Confirmation is on by default, since a dev server can hold unsaved state. A process surviving SIGKILL (essentially only when it isn't yours to signal) is surfaced as an error rather than silently reported as stopped.

### Open at login

**Settings › General › Open at login** registers the app with `SMAppService` (macOS 13+), the same mechanism System Settings › Login Items uses — so the system, not this app's settings file, is the source of truth. Flip it there and the toggle reflects it next time the Settings window opens.

The toggle only appears in a **packaged `.app`**. `SMAppService` registers an app *bundle*, and under `swift run` or the demo build there is no bundle to register — so rather than showing a control that would silently fail, it's hidden, exactly as the updates section is. If a registration does fail, the toggle snaps back to the system's real state instead of staying where you left it.

## Project layout

The reusable code lives in a library target, `StrapiMenuBarCore`; two thin executables (`StrapiMenuBar`, the real app, and `StrapiMenuBarDemo`, a fixed-data build for screenshots) supply only their own `@main`.

```
Package.swift
Sources/StrapiMenuBarCore/       the library: models, services, store, views
  AppDelegate.swift              dock-less (.accessory) activation policy
  AppSettings.swift              persisted settings (UserDefaults) — folders, IDE, interval
  MenuContentView.swift          the popover panel and instance rows
  SettingsView.swift             folder picker + depth steppers, IDE command, behaviour
  InstanceStore.swift            refresh orchestration, polling timer, kill state
  Models.swift                   WatchFolder, StrapiInstance, InstanceKind, StrapiCommand
  StrapiProcessService.swift     process-table discovery + CPUSampler
  KillService.swift              graceful tree termination with SIGKILL escalation
  IDEService.swift               open-in-IDE / open-URL / open-in-Finder
  LoginItemService.swift         "Open at login" via SMAppService (bundled .app only)
  Shell.swift                    runs external tools with an augmented PATH
Sources/StrapiMenuBar/
  App.swift                      @main app, MenuBarExtra + Settings window
Sources/StrapiMenuBarDemo/
  DemoApp.swift                  @main screenshot build seeded with fixed sample data
```

## Running the tests

```bash
swift test
```

The suite uses [Swift Testing](https://developer.apple.com/documentation/testing) (`import Testing`, `@Test`/`@Suite`/`#expect`) and covers the pure logic: `ps`/`lsof` parsing against **real captured output** (including the `DD-HH:MM:SS` elapsed-time form and duplicate port descriptors), the classifier's rejection of every real near-miss process, folder/depth matching, project-root resolution, tree collapsing and aggregation, the CPU sampler's delta arithmetic and its guards, settings persistence, `LoginItemService`'s unavailable-path contract (no bundle → not available, toggle/refresh inert, so tests never touch the real login-item registry), and the kill service's ordering and escalation (driven through injected signal hooks, so no real process is signalled).

## Prototype status

- **Working**: folder configuration with per-folder depth, instance discovery with forked-child collapsing, live port/uptime/CPU/memory, monorepo-vs-app tagging, open-in-IDE, open admin panel, graceful tree kill with confirmation and SIGKILL escalation, auto-refresh + manual refresh, dock-less menu bar presence, open at login (packaged builds).
- **Best-effort**: the port is whatever the tree is listening on, so an instance that hasn't bound yet (still booting) shows no port and no admin button until it does. CPU needs two scans before it reports. An instance whose cwd `lsof` can't read is skipped.
- **Not built**: no notifications.
