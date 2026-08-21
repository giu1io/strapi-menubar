# Releasing Strapi Menu Bar

This app ships as a **Developer ID–signed, notarized DMG** — a direct download
users drag into `/Applications`. No Mac App Store, no sandbox: the app inspects
the whole process table (`ps -A`, `lsof`), signals processes it doesn't own, and
launches the user's IDE through their login shell — all of which the sandbox
forbids.

The whole pipeline is [`scripts/release.sh`](scripts/release.sh). It builds a
universal (arm64 + x86_64) binary, assembles the `.app`, signs it with hardened
runtime, notarizes via Apple's notary service, staples the ticket, and produces
a signed + notarized `.dmg` under `dist/`.

## One-time setup

You need a paid Apple Developer account. Do these once per machine.

### 1. Create a "Developer ID Application" certificate

This is **not** the "Apple Development" cert used for day-to-day builds — it's the
one that lets apps run on machines that never signed in to your Apple ID.

Easiest path (Xcode): **Xcode ▸ Settings ▸ Accounts ▸ (your team) ▸ Manage
Certificates ▸ + ▸ Developer ID Application**. Xcode creates it **and installs it
(with its private key) into your login keychain automatically** — there is no
separate "store the certificate" step. `codesign` finds it there by name.

Confirm it's present and copy the exact identity string — you'll pass it as
`SIGN_IDENTITY`:

```bash
security find-identity -v -p codesigning
# → "Developer ID Application: Your Name (XXXXXXXXXX)"
```

### 2. Store notarization credentials in the keychain

`notarytool` needs credentials to talk to Apple's notary service. This is
**separate** from the signing certificate above. Store them once under a named
profile; the script then references only the profile name (`NOTARY_PROFILE`) and
never sees the underlying secret. Your Apple ID / Team ID / key are baked into
the profile at this step, so they never appear in the script or in this doc.

**Recommended — App Store Connect API key.** Not tied to a personal Apple ID,
revocable, and the modern default for automation. Creating keys requires
**Account Holder or Admin** access.

1. Go to [App Store Connect](https://appstoreconnect.apple.com) ▸ **Users and
   Access** ▸ **Integrations** tab ▸ **App Store Connect API** in the sidebar.
2. **Stay on the "Team Keys" sub-tab — do _not_ use "Individual Keys".** This is
   the one gotcha: Individual keys **cannot** use notaryTool, so notarization
   fails with an auth error. Only Team keys work.
3. Click **➕ (Generate API Key)**, name it (e.g. `notarize-strapi-menubar`),
   and give it the **Developer** access role — the least-privilege role that can
   submit for notarization.
4. Collect the three parts:
   - **Issuer ID** — a UUID at the top of the Keys page (shared across the team;
     use the "Copy" link).
   - **Key ID** — the ~10-char ID in the new key's row.
   - **`.p8` file** — click **Download** in that row. ⚠️ **Downloadable only
     once**; if lost, revoke and regenerate. Save it outside the repo, e.g.
     `~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8`.
5. Store the profile:

   ```bash
   xcrun notarytool store-credentials "strapi-menubar" \
       --key      ~/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8 \
       --key-id   "XXXXXXXXXX" \
       --issuer   "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
   ```
6. Verify the credentials work (an empty history is fine — an auth error is not):

   ```bash
   xcrun notarytool history --keychain-profile "strapi-menubar"
   ```

**Fallback — app-specific password.** Simpler, but tied to your Apple ID and
subject to rotation:

1. Create an app-specific password at [appleid.apple.com](https://appleid.apple.com)
   ▸ Sign-In and Security ▸ App-Specific Passwords ▸ +.
2. Store the profile (paste the password when prompted):

   ```bash
   xcrun notarytool store-credentials "strapi-menubar" \
       --apple-id "you@example.com" \
       --team-id  "XXXXXXXXXX"
   ```

Either way, `strapi-menubar` is the profile name you pass as `NOTARY_PROFILE`.

### 3. The Sparkle EdDSA signing key (auto-updates)

The app updates itself in place via [Sparkle](https://sparkle-project.org). Sparkle
verifies every downloaded update against an **EdDSA public key** baked into the
app's Info.plist; the matching **private key** signs each release's appcast and
never leaves your keychain.

**You almost certainly already have one.** Sparkle stores a single key per user
account, and its own docs are explicit: *"You only need one signing key, no
matter how many apps you embed Sparkle in."* Read the existing public key:

```bash
swift build   # ensures Sparkle's SwiftPM artifact is present
.build/artifacts/sparkle/Sparkle/bin/generate_keys -p
```

That ~44-char base64 string is what you pass as `SPARKLE_PUBLIC_ED_KEY` on every
release build (it's substituted into `SUPublicEDKey` in the plist). It's public by
design, so it's safe to keep in a note or even commit — but the **private** key
must never leave the keychain.

If `-p` prints nothing, no key exists yet; run `generate_keys` with no arguments
once to create the pair. (Running it when a key already exists is safe — it
reuses the existing key rather than overwriting it.)

> **Per-project keys, if you ever want them.** `generate_keys --account <name>`
> creates an isolated key, and both scripts accept `SPARKLE_ACCOUNT=<name>` to use
> it. The tradeoff is another key to back up; the shared key is Sparkle's
> recommended default.

> **Back up the private key.** If you lose it you can't sign updates that existing
> installs will accept — users would have to reinstall manually. Export it with
> `generate_keys -x private-key.txt`, store it somewhere safe (a password
> manager), then delete the file.

### How auto-update works here

- `SUFeedURL` points at
  `https://github.com/giu1io/strapi-menubar/releases/latest/download/appcast.xml`.
  GitHub redirects `/releases/latest/download/<asset>` to the newest release's
  asset, so the feed always resolves to the current release's appcast.
- `release.sh` bundles `Sparkle.framework` into the `.app`, signs its nested code
  (XPC services + the `Updater.app` helper) inside-out, and after building the
  DMG runs Sparkle's `generate_appcast` to produce a **signed** `appcast.xml`
  whose `<enclosure>` URL points at the DMG's release-asset location.
- `publish-release.sh` uploads **both** the DMG and `appcast.xml` to the GitHub
  release. Existing installs poll the feed, see the newer signed build, and
  update in place.

## Branches

Two long-lived branches, and one invariant: **every commit on `main` is a
released, tagged version.** `git log main` is a shipping history, which is what
keeps the README's download link from ever describing unreleased code.

- **`develop`** — the integration branch and the GitHub default. All feature
  branches cut from it and merge back into it.
- **`main`** — the release line. It only ever moves via a release merge, and
  every commit on it carries a tag.

```
develop  ──o──o──o──o──o──o──────o──o──o──   (all feature work)
          \                     /
main   ────────────────────────M─────────    (release merges only)
                               │
                             v1.0.0
```

**The merge into `main` must be `--no-ff`.** Two rules, both load-bearing:

- **Never squash-merge `develop` into `main`.** A squash commit has no parent
  link back to `develop`, so the *next* release merge re-presents every
  already-shipped change as new — conflicting against itself, every time.
- **Never fast-forward.** `main` would absorb each intermediate `develop` commit,
  so its commits would no longer be one-to-one with releases.

Feature → `develop` merges are unconstrained: squash or rebase, whichever you
prefer. Only `develop` → `main` has to be a merge commit.

### Branch naming

`<type>/<kebab-case-description>` — the prefix says what kind of change it is
before you open the diff, and it keeps branches grouped in `git branch` output
and in editor branch pickers.

| Prefix | For | Branches from | Merges into |
|---|---|---|---|
| `feature/` | new functionality | `develop` | `develop` |
| `fix/` | bug fixes | `develop` | `develop` |
| `docs/` | documentation only | `develop` | `develop` |
| `chore/` | deps, tooling, CI, housekeeping | `develop` | `develop` |
| `release/` | release stabilization, if ever needed | `develop` | `main` + `develop` |
| `hotfix/` | urgent patch to a shipped release | `main` | `main` + `develop` |

```
feature/per-folder-depth-picker
fix/port-missing-while-booting
docs/release-process
chore/bump-sparkle
hotfix/crash-on-launch
```

Describe the change, not the mechanism: `fix/child-process-survives-stop`
beats `fix/killservice-ordering`. Lowercase, hyphens between words, no trailing
issue numbers unless that's the clearest label available.

`release/` and `hotfix/` are the only prefixes that touch `main`, and neither is
in use yet — a single maintainer merging `develop` → `main` covers the normal
case.

`publish-release.sh` enforces the invariant before it tags anything — it refuses
to run off `main`, if `main` differs from `origin/main`, or if `origin/develop`
isn't merged in. Override with `RELEASE_BRANCH` / `INTEGRATION_BRANCH` for a
deliberate one-off.

## Cutting a release

First merge `develop` into `main` (see [Branches](#branches) — `--no-ff`, always):

```bash
git checkout develop && git pull
git checkout main && git pull
git merge --no-ff develop -m "Release v1.0.0"
git push origin main
```

Then tag the version (the script reads the marketing version from the latest git
tag) and run the pipeline with your identity and notary profile. Pull the
identity string straight from the keychain so nothing is hardcoded:

```bash
git tag v1.0.0

SIGN_IDENTITY="$(security find-identity -v -p codesigning \
                 | grep 'Developer ID Application' | head -1 \
                 | sed -E 's/^[^"]*"(.*)"$/\1/')" \
NOTARY_PROFILE="strapi-menubar" \
SPARKLE_PUBLIC_ED_KEY="$(.build/artifacts/sparkle/Sparkle/bin/generate_keys -p)" \
scripts/release.sh
```

(Or just paste the `SIGN_IDENTITY` string from step 1 if you prefer.) Output:
`dist/StrapiMenuBar-1.0.0.dmg`, signed, notarized, and stapled — ready to
upload to a GitHub release or hand to anyone. Notarization typically takes a
minute or two; `--wait` blocks until Apple returns a verdict.

## Publishing a GitHub release (one command)

[`scripts/publish-release.sh`](scripts/publish-release.sh) wraps the whole thing:
it checks the branch invariant, tags the current commit, pushes the tag, runs
`release.sh` to build the notarized DMG, then creates a GitHub release with an
auto-generated changelog and the DMG attached. Signing is **required** — it
refuses to publish an unsigned build. Needs `gh` installed and authenticated
(`gh auth login`), a clean working tree, and `main` checked out with `develop`
already merged in (see [Branches](#branches)).

```bash
SIGN_IDENTITY="$(security find-identity -v -p codesigning \
                 | grep 'Developer ID Application' | head -1 \
                 | sed -E 's/^[^"]*"(.*)"$/\1/')" \
NOTARY_PROFILE="strapi-menubar" \
SPARKLE_PUBLIC_ED_KEY="$(.build/artifacts/sparkle/Sparkle/bin/generate_keys -p)" \
scripts/publish-release.sh v1.0.0
```

Afterwards, merge the release commit back so `develop` doesn't drift:

```bash
git checkout develop && git merge main && git push origin develop
```

The changelog is generated by
[`scripts/changelog.sh`](scripts/changelog.sh) from the commits since the
previous tag — see [Changelog](#changelog) below. If tagging or the build fails,
the local tag is rolled back so you
can safely re-run. Options via env var: `DRAFT=1` (create the release as a draft
to review before it goes public), `PRERELEASE=1` (mark it a pre-release),
`REMOTE=…` (push the tag somewhere other than `origin`), `RELEASE_BRANCH=…` /
`INTEGRATION_BRANCH=…` (override the branch guards for a deliberate one-off).

### Environment variables

| Variable | Purpose | Default |
|---|---|---|
| `SIGN_IDENTITY` | Developer ID Application cert string | *(unsigned build)* |
| `NOTARY_PROFILE` | `notarytool store-credentials` profile name | *(no notarization)* |
| `SPARKLE_PUBLIC_ED_KEY` | Sparkle EdDSA public key (→ `SUPublicEDKey`, signs the appcast). **Required for a signed release** — `release.sh` aborts if `SIGN_IDENTITY` is set but this is not, since a signed build without it ships an updater that fails at runtime ("The updater failed to start"). | *(no appcast; update disabled — unsigned builds only)* |
| `SPARKLE_ACCOUNT` | Non-default keychain account for the Sparkle key | *(Sparkle default)* |
| `VERSION` | Marketing version (`CFBundleShortVersionString`) | latest git tag, else `0.0.0` |
| `BUILD_NUMBER` | `CFBundleVersion`. A UTC timestamp rather than a commit count: a count is branch-relative, so a `develop` build would report a *lower* version than the release built from `main`, and Sparkle uses `CFBundleVersion` to decide what's an update. | `YYYYMMDDhhmm` (UTC) |
| `SKIP_DMG` | `1` = stop after the `.app` (no DMG) | `0` |
| `TEST_RELEASE` | `1` = signed + notarized DMG for local testing, no appcast (nothing published) | `0` |
| `RELEASE_BRANCH` | Branch releases are cut from (`publish-release.sh` refuses to run elsewhere) | `main` |
| `INTEGRATION_BRANCH` | Branch that must already be merged into `RELEASE_BRANCH` | `develop` |

### Changelog

[`scripts/changelog.sh`](scripts/changelog.sh) writes the release body, replacing
`gh --generate-notes`. The built-in emitted one flat "What's Changed" list of PR
titles and leaned on the compare link to explain the release; this groups the
same commits under **Added / Fixed / Changed / Removed / Documentation**, links
each `(#N)`, and keeps the compare link as a footer.

Sections are chosen from the leading verb of the commit subject, which is why
commits here are written in the imperative ("Add …", "Fix …") — the subject *is*
the changelog line. The verb is then stripped so the entry doesn't stutter
against its heading ("## Fixed" + "Stop confirmation being unclickable…"). A
subject that matches no known verb lands in **Changed** rather than being
dropped: a changelog that silently omits a commit is worse than one with a vague
heading. Merge commits are excluded, so the `--no-ff` merge of `develop` into
`main` doesn't list every change twice.

Preview the notes for the next release before cutting it:

```bash
scripts/changelog.sh HEAD "$(git describe --tags --abbrev=0)"
```

Run it with no second argument to summarize the whole history (what a first
release gets). Contributors are credited by commit author and `Co-authored-by:`
trailer, minus the Claude trailer.

## Test release (signed + notarized, not published)

To rehearse the full production pipeline — sign, `notarytool submit --wait`,
staple, DMG — and get an artifact you can hand to another Mac *without* tagging
or uploading anything to GitHub, set `TEST_RELEASE=1`:

```bash
SIGN_IDENTITY="$(security find-identity -v -p codesigning \
                 | grep 'Developer ID Application' | head -1 \
                 | sed -E 's/^[^"]*"(.*)"$/\1/')" \
NOTARY_PROFILE="strapi-menubar" \
SPARKLE_PUBLIC_ED_KEY="$(.build/artifacts/sparkle/Sparkle/bin/generate_keys -p)" \
TEST_RELEASE=1 scripts/release.sh
```

No git tag is needed. With `VERSION` unset the build version defaults to
`<latest-tag>-next` (e.g. `1.0.0-next`) instead of the bare latest tag, so the
artifact is obviously a scratch prerelease and — per semver — sorts *below* the
eventual real release. Pass `VERSION=…` to override.

This is identical to a real signed build except it **skips the appcast**: the
appcast's `<enclosure>` URL points at a `releases/download/vX.Y.Z/` asset that
only exists after [`publish-release.sh`](scripts/publish-release.sh) has run, so
a test build deliberately emits none (a stray appcast pointing at a missing URL
would be worse than none). Verify the result with the commands under
[Verifying a finished DMG](#verifying-a-finished-dmg).

## Local smoke test (no signing)

With neither `SIGN_IDENTITY` nor `NOTARY_PROFILE` set, the script produces an
**unsigned** `.app` + DMG for testing on this machine only. It will not open on
other Macs (Gatekeeper blocks it):

```bash
scripts/release.sh
open dist/StrapiMenuBar.app
```

## Verifying a finished DMG

```bash
# Signature + notarization ticket:
spctl -a -t open --context context:primary-signature -vvv dist/StrapiMenuBar-1.0.0.dmg
xcrun stapler validate dist/StrapiMenuBar-1.0.0.dmg

# The app inside, once installed:
codesign --verify --deep --strict --verbose=2 /Applications/StrapiMenuBar.app
spctl -a -vvv /Applications/StrapiMenuBar.app   # → "accepted / Notarized Developer ID"
```

## Swapping in a real icon

The placeholder icon is generated by
[`packaging/make-icon.swift`](packaging/make-icon.swift) into
`packaging/icon-1024.png`. Replace that PNG with a real 1024×1024 (or larger,
square) design — the release script rebuilds `AppIcon.icns` from it on every run.
Delete `make-icon.swift` once you no longer need the generated placeholder.
