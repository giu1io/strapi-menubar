#!/usr/bin/env bash
#
# release.sh — build, bundle, sign, notarize, and package StrapiMenuBar into a
# distributable DMG. Pure SwiftPM; no Xcode project required.
#
# Pipeline:
#   1. swift build -c release            → release binary
#   2. assemble StrapiMenuBar.app      → Info.plist + AppIcon.icns + binary
#   3. codesign --options runtime        → hardened runtime, Developer ID cert
#   4. notarytool submit --wait          → Apple notary service (skipped if unsigned)
#   5. stapler staple                    → embed the ticket in the .app
#   6. create DMG + sign + notarize + staple the DMG
#
# Usage:
#   scripts/release.sh                   # unsigned local build (smoke test only)
#   SIGN_IDENTITY="$(security find-identity -v -p codesigning | ...)" \
#   NOTARY_PROFILE="strapi-menubar"    \
#   scripts/release.sh                   # full signed + notarized DMG
#   SIGN_IDENTITY=… NOTARY_PROFILE=… TEST_RELEASE=1 \
#   scripts/release.sh                   # signed + notarized DMG for local test,
#                                        #   no appcast (nothing published)
#
# Environment variables:
#   SIGN_IDENTITY   Developer ID Application cert (the full string as shown by
#                   `security find-identity -v -p codesigning`). If unset, the
#                   build is left UNSIGNED and notarization is skipped.
#   NOTARY_PROFILE  notarytool keychain profile name created once via
#                   `xcrun notarytool store-credentials` — with either an App
#                   Store Connect API key (recommended) or an app-specific
#                   password. The Apple ID / Team ID / key are baked into that
#                   profile, so this script never needs them directly. See
#                   RELEASING.md. If unset, signing still runs but notarization
#                   is skipped.
#   VERSION         Marketing version (CFBundleShortVersionString). Defaults to
#                   the latest git tag (without leading v), else 0.0.0.
#   BUILD_NUMBER    CFBundleVersion. Defaults to a UTC timestamp (YYYYMMDDhhmm),
#                   which is monotonic no matter which branch the build was cut
#                   from — see the note at the assignment below.
#   SKIP_DMG        If set to 1, stops after producing the .app (no DMG).
#   TEST_RELEASE    If set to 1, produces a fully signed + notarized + stapled DMG
#                   for local verification WITHOUT the publish-only appcast step.
#                   No git tag is required: when VERSION is unset it defaults to
#                   "<latest-tag>-next" (e.g. 1.0.0-next) rather than the bare
#                   latest tag, so the build is obviously a scratch prerelease and
#                   doesn't claim the last release's version. The appcast's
#                   <enclosure> URL points at a GitHub release asset that only
#                   exists once publish-release.sh has run, so a test build must
#                   not emit one (a stray appcast pointing at a missing URL is
#                   worse than none). Everything else — sign, notarytool submit
#                   --wait, staple, DMG — runs exactly as in a real release, so
#                   this is the way to confirm a notarized artifact opens cleanly
#                   on another Mac before cutting the actual release.
#   SPARKLE_PUBLIC_ED_KEY
#                   Base64 EdDSA public key baked into Info.plist (SUPublicEDKey).
#                   Sparkle verifies every downloaded update against it. Generate
#                   the key pair once with Sparkle's `generate_keys` (stores the
#                   private key in the keychain, prints the public key). If unset,
#                   the token is left in the plist and auto-update won't verify —
#                   fine for an unsigned local smoke test. See RELEASING.md.
#   SPARKLE_ACCOUNT generate_keys/sign_update keychain account, if you created the
#                   key under a non-default name. Defaults to Sparkle's default.
#
# Sparkle auto-update: the release binary links Sparkle.framework (via SwiftPM's
# binary artifact). This script copies the universal framework into
# Contents/Frameworks, fixes the app's rpath so it resolves at runtime, signs the
# framework's nested code (XPC services + Updater.app) inside-out, and — after the
# DMG is built — generates a signed appcast.xml that publish-release.sh uploads to
# the GitHub release. The app's SUFeedURL points at that appcast.
set -euo pipefail

# ── Paths ────────────────────────────────────────────────────────────────────
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP_NAME="StrapiMenuBar"
DISPLAY_NAME="Strapi Menu Bar"
BUNDLE_ID="com.giuliomontagner.StrapiMenuBar"
PKG_DIR="$REPO_ROOT/packaging"
BUILD_DIR="$REPO_ROOT/.build/release"
DIST_DIR="$REPO_ROOT/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"

# Sparkle's binary artifact ships the universal framework and the CLI tools
# (generate_appcast / sign_update / generate_keys) under .build/artifacts.
SPARKLE_ARTIFACT="$REPO_ROOT/.build/artifacts/sparkle/Sparkle"
SPARKLE_FRAMEWORK="$SPARKLE_ARTIFACT/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
SPARKLE_BIN="$SPARKLE_ARTIFACT/bin"

# ── Version ──────────────────────────────────────────────────────────────────
# Latest tag (without leading v), or 0.0.0 if the repo has no tags yet.
LATEST_TAG_VERSION="$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || echo "0.0.0")"
if [[ -z "${VERSION:-}" ]]; then
    if [[ "${TEST_RELEASE:-0}" == "1" ]]; then
        # A test build must not claim the last release's exact version — mark it
        # as a prerelease of the latest tag (e.g. 1.0.0-next) so it's obviously a
        # scratch build and, per semver, sorts BELOW the eventual 1.0.0 release.
        VERSION="${LATEST_TAG_VERSION}-next"
    else
        VERSION="$LATEST_TAG_VERSION"
    fi
fi
# A UTC timestamp, not a commit count. `git rev-list --count HEAD` is
# branch-relative, so a build cut from develop reports a LOWER CFBundleVersion
# than the release built from main — and Sparkle compares CFBundleVersion to
# decide what counts as an update, so a non-monotonic value can make it offer a
# downgrade or refuse a real update. A timestamp is monotonic regardless of
# branch, and unlike a commit count it needs no history (CI checkouts are
# shallow by default).
BUILD_NUMBER="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}"
COPYRIGHT="Copyright © $(git log -1 --format=%cd --date=format:%Y 2>/dev/null || echo 2026) Giulio Montagner"

echo "▸ ${DISPLAY_NAME} ${VERSION} (build ${BUILD_NUMBER})"

# ── 1. Build ─────────────────────────────────────────────────────────────────
echo "▸ swift build -c release (universal)"
BUILD_ARGS=(-c release --arch arm64 --arch x86_64)
swift build "${BUILD_ARGS[@]}"
# The universal binary lands in a merged products dir; --show-bin-path reports it
# without rebuilding. Fall back to the plain release dir if the layout differs.
BINARY="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/${APP_NAME}"
if [[ ! -f "$BINARY" ]]; then
    BINARY="$BUILD_DIR/${APP_NAME}"
fi
echo "  binary: $BINARY"
file "$BINARY"

# ── 2. Assemble the .app bundle ──────────────────────────────────────────────
echo "▸ assembling ${APP_NAME}.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BINARY" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

# Info.plist from template, with tokens substituted. SUPublicEDKey is the
# Sparkle EdDSA public key. Sparkle refuses to start its updater unless this is a
# valid base64 EdDSA key — an unsubstituted placeholder (or empty string) makes
# every "Check for Updates" fail with "The updater failed to start" at runtime.
#
# So the rule is: a *signed* build (SIGN_IDENTITY set) MUST carry a real key —
# bail out loudly rather than ship a guaranteed-broken updater. This covers both a
# real release and a TEST_RELEASE build (also signed), where catching exactly this
# "updater failed to start" case before publishing is the whole point. An unsigned
# local smoke-test build has no working updater anyway (Sparkle won't apply
# unsigned updates), so there we leave the placeholder and move on.
if [[ -z "${SPARKLE_PUBLIC_ED_KEY:-}" ]]; then
    if [[ -n "${SIGN_IDENTITY:-}" ]]; then
        echo "✗ SPARKLE_PUBLIC_ED_KEY is unset but SIGN_IDENTITY is set." >&2
        echo "  A signed build with no Sparkle public key ships an updater that" >&2
        echo "  fails at runtime with 'The updater failed to start'. Export the key" >&2
        echo "  (see RELEASING.md) — this holds for a real release and a" >&2
        echo "  TEST_RELEASE build alike — or unset SIGN_IDENTITY for an unsigned" >&2
        echo "  local build." >&2
        exit 1
    fi
    echo "▸ SPARKLE_PUBLIC_ED_KEY not set — unsigned build keeps the placeholder key"
    echo "  (its updater is inert; unsigned updates don't apply anyway)."
    SPARKLE_PUBLIC_ED_KEY="__SPARKLE_PUBLIC_ED_KEY__"
fi
sed -e "s/__SHORT_VERSION__/${VERSION}/g" \
    -e "s/__BUILD_VERSION__/${BUILD_NUMBER}/g" \
    -e "s|__COPYRIGHT__|${COPYRIGHT}|g" \
    -e "s|__SPARKLE_PUBLIC_ED_KEY__|${SPARKLE_PUBLIC_ED_KEY}|g" \
    "$PKG_DIR/Info.plist.template" > "$APP_BUNDLE/Contents/Info.plist"

# ── Bundle Sparkle.framework ─────────────────────────────────────────────────
# The release binary links @rpath/Sparkle.framework. Copy the universal
# framework into Contents/Frameworks and add an rpath so it resolves at runtime
# from inside the .app (the binary otherwise only searches @loader_path).
if [[ -d "$SPARKLE_FRAMEWORK" ]]; then
    echo "▸ bundling Sparkle.framework"
    mkdir -p "$APP_BUNDLE/Contents/Frameworks"
    # -R preserves the Versions/Current symlink layout Sparkle needs.
    cp -R "$SPARKLE_FRAMEWORK" "$APP_BUNDLE/Contents/Frameworks/"
    # SwiftPM's release binary usually already carries this rpath; only add it if
    # missing so we don't create a duplicate LC_RPATH (which can trip codesign).
    APP_BINARY="$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
    if ! otool -l "$APP_BINARY" | grep -q "@executable_path/../Frameworks"; then
        install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BINARY"
    fi
else
    echo "  ⚠ Sparkle.framework not found at $SPARKLE_FRAMEWORK"
    echo "    Run 'swift build -c release --arch arm64 --arch x86_64' first;"
    echo "    the app will not launch without the framework bundled."
fi

# Icon: build AppIcon.icns from the 1024 source into an .iconset.
echo "▸ building AppIcon.icns"
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
    sips -z "$s" "$s"        "$PKG_DIR/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png"    >/dev/null
    d=$((s * 2))
    sips -z "$d" "$d"        "$PKG_DIR/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "  bundle: $APP_BUNDLE"

# ── 3. Code signing ──────────────────────────────────────────────────────────
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    echo "▸ SIGN_IDENTITY not set — leaving the app UNSIGNED (local smoke test only)."
    echo "  This build will NOT open on other Macs. See RELEASING.md."
else
    echo "▸ codesign (hardened runtime): $SIGN_IDENTITY"
    # No --entitlements: this app needs none. It isn't sandboxed, does no JIT,
    # and loads no third-party plugins, so the default hardened runtime is
    # exactly right. (An empty entitlements plist is not a no-op — codesign's
    # AMFI parser rejects a keyless <dict>, failing the sign step.)
    #
    # Sparkle DOES add nested code (XPC services + the Updater.app helper), which
    # must be signed inside-out — innermost first, the outer .app last — because
    # the outer seal records the inner signatures. --deep is deprecated and won't
    # apply the hardened runtime to every nested Mach-O correctly, so we sign each
    # nested item explicitly.
    FW="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
    if [[ -d "$FW" ]]; then
        echo "  signing Sparkle nested code"
        # Order matters: XPC services and the updater helper, then the framework.
        SPARKLE_NESTED=(
            "$FW/Versions/B/XPCServices/Downloader.xpc"
            "$FW/Versions/B/XPCServices/Installer.xpc"
            "$FW/Versions/B/Updater.app/Contents/MacOS/Autoupdate"
            "$FW/Versions/B/Updater.app"
            "$FW/Versions/B/Autoupdate"
            "$FW/Versions/B"
        )
        for item in "${SPARKLE_NESTED[@]}"; do
            [[ -e "$item" ]] || continue
            codesign --force --timestamp --options runtime \
                --sign "$SIGN_IDENTITY" "$item"
        done
    fi

    echo "  signing app bundle"
    codesign --force --timestamp \
        --options runtime \
        --sign "$SIGN_IDENTITY" \
        "$APP_BUNDLE"
    echo "▸ verifying signature"
    codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
    codesign --display --verbose=2 "$APP_BUNDLE" 2>&1 | grep -E "Authority|TeamIdentifier|Identifier" || true
fi

# ── 4. Notarize the .app (via a zip) ─────────────────────────────────────────
notarize() {
    local target="$1"
    if [[ -z "${NOTARY_PROFILE:-}" ]]; then
        echo "  NOTARY_PROFILE not set — skipping notarization of $(basename "$target")."
        return 0
    fi
    echo "▸ notarizing $(basename "$target")"
    xcrun notarytool submit "$target" \
        --keychain-profile "$NOTARY_PROFILE" \
        --wait
}

if [[ -n "${SIGN_IDENTITY:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
    ZIP="$DIST_DIR/${APP_NAME}.zip"
    echo "▸ zipping app for notarization"
    ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP"
    notarize "$ZIP"
    echo "▸ stapling ticket to the .app"
    xcrun stapler staple "$APP_BUNDLE"
    xcrun stapler validate "$APP_BUNDLE"
    rm -f "$ZIP"
fi

if [[ "${SKIP_DMG:-0}" == "1" ]]; then
    echo "✓ SKIP_DMG=1 — done. App at: $APP_BUNDLE"
    exit 0
fi

# ── 5. Build the DMG ─────────────────────────────────────────────────────────
DMG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}.dmg"
echo "▸ building DMG: $DMG_PATH"
rm -f "$DMG_PATH"

# Staging dir with the app + an /Applications symlink (drag-to-install layout).
STAGE="$(mktemp -d)/dmg"
mkdir -p "$STAGE"
cp -R "$APP_BUNDLE" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

hdiutil create \
    -volname "$DISPLAY_NAME" \
    -srcfolder "$STAGE" \
    -ov -format UDZO \
    "$DMG_PATH"

# ── 6. Sign + notarize + staple the DMG ──────────────────────────────────────
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    echo "▸ signing DMG"
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
fi
if [[ -n "${SIGN_IDENTITY:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
    notarize "$DMG_PATH"
    echo "▸ stapling ticket to the DMG"
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
fi

# ── 7. Generate the signed appcast ───────────────────────────────────────────
# Sparkle's generate_appcast reads each archive in a directory, extracts its
# version, EdDSA-signs it with the private key from the keychain, and writes
# appcast.xml. We run it against a dir holding only this release's DMG so the
# feed describes exactly this version; GitHub's /releases/latest/download/
# redirect then always serves the newest release's appcast (see SUFeedURL).
#
# --download-url-prefix makes each <enclosure url> absolute, pointing at where
# the DMG will live as a GitHub release asset. publish-release.sh uploads both
# the DMG and appcast.xml to the vX.Y.Z release, so the URL resolves.
APPCAST_PATH="$DIST_DIR/appcast.xml"
if [[ "${TEST_RELEASE:-0}" == "1" ]]; then
    echo "▸ TEST_RELEASE=1 — skipping appcast (its enclosure URL points at a"
    echo "  GitHub release asset that doesn't exist for a test build)."
elif [[ -x "$SPARKLE_BIN/generate_appcast" ]]; then
    if [[ -n "${SPARKLE_PUBLIC_ED_KEY:-}" && "$SPARKLE_PUBLIC_ED_KEY" != "__SPARKLE_PUBLIC_ED_KEY__" ]]; then
        echo "▸ generating signed appcast: $APPCAST_PATH"
        # Isolate this DMG so the appcast has exactly one item for this version.
        APPCAST_STAGE="$(mktemp -d)/appcast"
        mkdir -p "$APPCAST_STAGE"
        cp "$DMG_PATH" "$APPCAST_STAGE/"

        GEN_ARGS=(--download-url-prefix
                  "https://github.com/giu1io/strapi-menubar/releases/download/v${VERSION}/")
        [[ -n "${SPARKLE_ACCOUNT:-}" ]] && GEN_ARGS+=(--account "$SPARKLE_ACCOUNT")

        "$SPARKLE_BIN/generate_appcast" "${GEN_ARGS[@]}" "$APPCAST_STAGE"
        cp "$APPCAST_STAGE/appcast.xml" "$APPCAST_PATH"
        echo "  appcast: $APPCAST_PATH"
    else
        echo "▸ skipping appcast (SPARKLE_PUBLIC_ED_KEY unset — unsigned build)"
    fi
else
    echo "  ⚠ generate_appcast not found at $SPARKLE_BIN — skipping appcast."
fi

echo ""
echo "✓ Done."
echo "  App: $APP_BUNDLE"
echo "  DMG: $DMG_PATH"
[[ -f "$APPCAST_PATH" ]] && echo "  Appcast: $APPCAST_PATH"
if [[ "${TEST_RELEASE:-0}" == "1" ]]; then
    echo ""
    echo "  ⓘ TEST_RELEASE build — signed & notarized but NOT published (no appcast)."
    echo "    Verify it opens on another Mac:"
    echo "      xcrun stapler validate \"$DMG_PATH\""
    echo "      spctl -a -t open --context context:primary-signature -vvv \"$DMG_PATH\""
fi
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    echo ""
    echo "  ⚠ This DMG is UNSIGNED — for local testing only. Set SIGN_IDENTITY"
    echo "    and NOTARY_PROFILE for a distributable build. See RELEASING.md."
fi
