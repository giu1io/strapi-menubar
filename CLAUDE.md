# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A macOS menu bar app (SwiftUI `MenuBarExtra`, macOS 13+) that lists every running Strapi instance on the machine, scoped to user-configured folders, and lets you open each one in an IDE or in the browser, or stop it. Built with Swift Package Manager — no Xcode project.

The structure is a `Core` library plus thin `@main` executables, `AppSettings → Store → View` one-way data flow, and all external tools funnelled through `Shell.run`. Preserve that shape when making architectural changes.

## Commands

```bash
swift run StrapiMenuBar        # build + run (menu bar icon, no Dock icon)
swift build                    # debug build
swift build -c release         # release binary at .build/release/StrapiMenuBar
swift run StrapiMenuBarDemo    # boot the UI with fixed sample data (for screenshots)
swift test                     # run the unit tests (Swift Testing)
```

Quit the running app via **Quit** in the panel or Ctrl-C in its terminal.

## Architecture

The reusable code — models, services, store, SwiftUI views — lives in `StrapiMenuBarCore` (`Sources/StrapiMenuBarCore/`). Two thin executable targets depend on it and supply only their own `@main`: `StrapiMenuBar` (the real app) and `StrapiMenuBarDemo` (a screenshot build seeding `InstanceStore(settings:demoInstances:)` with fixed data — no timer, no scanning). Tests `@testable import StrapiMenuBarCore`. Data flows one direction: **Settings → Store → View.**

- **`AppSettings`** (`ObservableObject`, UserDefaults-backed) holds the watched folders, IDE command template, refresh interval and the kill-confirmation flag. Takes an injectable `UserDefaults` so tests and the demo use throwaway suites instead of the user's real settings.
- **`InstanceStore`** (`@MainActor ObservableObject`) owns the live `[StrapiInstance]`. It subscribes to `AppSettings` via Combine — a folder change triggers a re-scan, an interval change reschedules the timer.
- Views (`MenuContentView`, `SettingsView`) receive both via `.environmentObject`.

**Nothing in the panel may open a second window.** The `MenuBarExtra(.window)` panel closes the moment it resigns key, so presenting a `confirmationDialog`, `alert`, `sheet`, popover or `NSAlert` from inside it dismisses the panel and tears down the host view — the dialog is left on screen but orphaned, its buttons bound to a view that no longer exists, so clicking them does nothing. That was the stop-confirmation bug. Confirmations and prompts belong **inline, inside the panel's own window**: `InstanceRow` swaps its contents for the confirmation rather than presenting one. Reset that inline state `.onAppear` — the panel keeps its view tree alive between openings, so a prompt left on screen when the user clicks away is still there next time. The **Settings** window is the sanctioned exception, and only because it goes through `showSettings()`, which switches the activation policy to `.regular` and activates the app first, accepting the panel dismissal as the cost.

**One refresh cadence, not two.** Splitting slow structure from fast activity only pays off when those come from different sources. Here everything on a row (existence, port, CPU, uptime) falls out of the same two batched calls, so there is nothing to poll at a different rate. Don't add a second timer without a source that actually warrants it.

**All external tools run through `Shell.run`**, never `Process` directly — it prepends Homebrew + system dirs to `PATH` (menu-bar apps launch with a minimal PATH), gives every command a `/dev/null` stdin, drains stdout/stderr **concurrently** (a `ps -A` with long node command lines blows past the 64KB pipe buffer and would deadlock otherwise), and enforces a timeout watchdog.

**IDE launching is the exception** (`IDEService.open`). Its constraints were hard-won — don't relax any of them:

- Run the template through the user's **login shell with their interactive rc explicitly sourced**. IDE launchers (`code`, `cursor`, `idea`) are typically installed on the PATH set up by that rc file, so a non-login shell can't find them.
- **Never an *interactive* shell.** `-i` deadlocks: the app has no controlling tty, so the shell blocks waiting on one.
- **Always off the main thread.** Sourcing a real rc file can take hundreds of milliseconds, which would visibly hang the panel.

## Detection (`StrapiProcessService.swift`)

Process scanning is the *correct* approach here, not a fallback: Strapi keeps no registry of running servers, so a dev server's existence **is** a process. Reading a tool's own on-disk state would be preferable where one exists — here there is none. What's avoided is the expensive part: one `ps -A`, one `lsof` for ports, and one batched `lsof` for cwds per refresh. No per-process shelling out, no sampling loop.

Three rules that must not be relaxed:

1. **Collapse the tree to its root.** Strapi's CLI forks a reload child, so `strapi.js develop` appears twice for one instance (plus esbuild helpers). A Strapi process whose parent is also Strapi is the child and gets no row of its own. Port/CPU/memory for the whole tree are attributed to the root. CPU **must** be summed across the tree — the forked child does the real work, so the root alone reads ~0%.
2. **Anchor classification on the script path, then the subcommand.** A running Strapi project's tree is full of processes whose *paths* contain "strapi": the `yarn`/`yarn-4.x.cjs` launchers, `nx` daemons and plugin workers under `node_modules/nx/`, `esbuild --service` helpers. `classify` therefore looks for a real entry point (`node_modules/.bin/strapi`, `@strapi/strapi/bin.js`, `packages/core/strapi/bin/strapi.js`) among the tokens and requires the next non-flag argument to be `develop` or `start` — which also excludes one-shot `build`/`ts:generate-types` runs that would flicker in and out of the list. The near-miss list is pinned in `ClassificationTests`; add to it rather than loosening the matcher.
3. **Never assume the port.** Two concurrent instances mean the second is on 1360 or whatever is free, so 1337 is a guess that sends the user to the wrong admin panel. Ports come from `lsof`, checked across the tree, deduped per pid (one process lists the same port on several fds). No port → no port shown, admin button hidden.

`projectRoot` walks up from the cwd preferring a `.git` root over an inner `package.json`, so a monorepo instance running in `examples/getstarted` opens the whole checkout while the row caption still shows the subfolder.

### CPU: `CPUSampler`, not `ps -o pcpu`

**`pcpu` is a lifetime average and is unusable here.** A server up for hours reads ~0% regardless of load — verified on a real instance, 40 concurrent admin requests moved it 0.0% → 0.1%. Shipping it as the headline "busy?" number would actively mislead.

So `ps -o time` (cumulative CPU seconds) is read instead and `CPUSampler` divides the delta by the wall-clock gap between scans — true instantaneous load, no extra call, and the same 40 requests measured **5%** this way. Invariants baked into the tests: no baseline → **nil**, never a fabricated `0%`; a backwards counter (recycled pid) is dropped, never negative; a ~zero time gap yields nothing rather than a divide-by-zero spike; multi-core readings above 100% are **not** clamped.

The sampler is mutable state spanning scans, so it lives on `InstanceStore` (main-actor) while the shelling-out happens off it: `refresh()` fetches raw rows off the main actor, hops back to sample, then assembles. Don't move the sampler into the detached closure — concurrent mutation.

## Killing (`KillService.swift`)

SIGTERM the enumerated tree, poll for up to `escalationDelay` (3s), SIGKILL survivors, then re-scan.

- **Signal the enumerated pids, never the process group.** `killpg` would take down the terminal that launched the server — and under `swift run`, this app. Signalling only the root leaves the forked child holding the port.
- **Children before the root** (the pid list arrives breadth-first from the root, so it's reversed). Killing the root first lets the reload supervisor reap and respawn its child, and the instance appears to survive.
- `sendSignal`/`alive` refuse pid ≤ 1 (pid 0 means "the whole process group" to `kill(2)`; pid 1 is launchd). `alive` treats `EPERM` as alive — only `ESRCH` is genuinely gone.
- Surviving SIGKILL surfaces as a user-visible error; never report a failed stop as success.

The signaller, liveness check and sleep are all injectable so the tests exercise ordering and escalation without touching a real process. Keep them that way.

## Conventions

- `Models.swift` holds the value types (`WatchFolder`, `StrapiInstance`, `InstanceKind`, `StrapiCommand`). Display formatting (`uptimeLabel`, `memoryLabel`, `cpuLabel`, `subtitle`, `adminURL`) lives there as derived properties, not in the views.
- Missing data renders as **absent**, not as a zero or a default: no port → no admin button; no CPU sample yet → no CPU in the caption. `metricsLine` joins only the parts that resolved, so there are never stray `·` separators.
- Depth matching is a pure path comparison (`matches(cwd:folders:)`) — it must never walk the filesystem. Every Strapi project carries a `node_modules`, so a directory walk would be both slow and pointless when `ps` already reports exactly where each instance runs.
- The app is dock-less: `AppDelegate` sets `.accessory` activation policy. Keep it that way.
- Tests use Swift Testing and are driven by **real captured `ps`/`lsof` output** rather than invented strings. When fixing a parsing bug, capture the real shape first and add it to the fixtures.

## Packaging and releases

`scripts/release.sh` (universal build → `.app` → sign → notarize → staple → DMG →
signed appcast) and `scripts/publish-release.sh` (branch guards → tag → push →
build → `gh release create`). Full setup and rationale in `RELEASING.md`; the
constraints that bite:

- **Sparkle lives in the app target only.** `UpdaterInterface` (Core) is a
  dependency-free `ObservableObject` the views bind to; `UpdaterController` (app)
  owns the real `SPUStandardUpdaterController` and pushes state into it. Core must
  never import Sparkle, or the test and demo builds start linking the framework.
- **A signed build must carry a real `SPARKLE_PUBLIC_ED_KEY`.** Shipping the
  unsubstituted placeholder produces an app whose every update check fails with
  "The updater failed to start", so `release.sh` aborts rather than build one.
- **Sparkle's nested code is signed inside-out** — XPC services and the
  `Updater.app` helper before the outer bundle, because the outer seal records the
  inner signatures. `--deep` is deprecated and gets the hardened runtime wrong.
- **`CFBundleVersion` is a UTC timestamp, not a commit count.** A count is
  branch-relative, so a `develop` build would report a *lower* version than the
  release cut from `main` — and Sparkle compares `CFBundleVersion` to decide what
  counts as an update.
- **`main` only moves via a `--no-ff` merge from `develop`**, and every commit on
  it is a tagged release. `publish-release.sh` enforces this before it tags.

## Open at login (`LoginItemService`)

Launch-at-login is a `@MainActor ObservableObject` in Core (`LoginItemService`)
wrapping `SMAppService.mainApp` (macOS 13+, from the system `ServiceManagement`
framework — no third-party dep, so unlike Sparkle it can live in Core rather than
the app target). The **system** is the source of truth here, not `AppSettings`:
macOS remembers the registration and the user can also flip it in System Settings
› Login Items, so the service reads/writes `SMAppService` directly and mirrors the
status into a published `isEnabled` for the Settings toggle; `refresh()` (called
on the settings window's `.onAppear`) re-reads the live status. Registration only
works for a real bundled `.app`, so `isAvailable` gates the "General → Open at
login" section the same way `UpdaterInterface.isAvailable` gates the updates
section — hidden under `swift run`/demo, so there's never a dead toggle that
silently fails. Both app targets inject it into the environment for the Settings
window only (nothing in the panel exposes it); the demo's instance reports
unavailable. A failed register/unregister snaps `isEnabled` back to the real
status so the toggle never lies about what the system will do.

## Not built

No notifications.
