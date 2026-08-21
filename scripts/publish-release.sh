#!/usr/bin/env bash
#
# publish-release.sh — cut a full GitHub release for StrapiMenuBar.
#
# One command turns a version number into a published release:
#   0. validate the branch (on main, synced with origin, develop merged in)
#   1. validate the requested version (clean semver, not already released)
#   2. tag the current commit           → annotated git tag vX.Y.Z
#   3. push the tag to origin
#   4. scripts/release.sh                → signed + notarized + stapled DMG
#   5. gh release create                 → GitHub release with a grouped
#                                          changelog (scripts/changelog.sh)
#                                          + the DMG attached
#
# Signing is REQUIRED: this script refuses to publish unless SIGN_IDENTITY and
# NOTARY_PROFILE are set, so a public release can never ship an unsigned DMG.
# (For an unsigned local smoke test, call scripts/release.sh directly.)
#
# Usage:
#   SIGN_IDENTITY="Developer ID Application: … (TEAMID)" \
#   NOTARY_PROFILE="strapi-menubar" \
#   scripts/publish-release.sh v1.2.0
#
# Arguments:
#   <version>       The release version, e.g. v1.2.0 (the leading v is optional
#                   and normalized in). Must be semver MAJOR.MINOR.PATCH.
#
# Environment variables:
#   SIGN_IDENTITY   Developer ID Application cert — REQUIRED. See RELEASING.md.
#   NOTARY_PROFILE  notarytool keychain profile — REQUIRED. See RELEASING.md.
#   SPARKLE_PUBLIC_ED_KEY
#                   Sparkle EdDSA public key — REQUIRED. Baked into Info.plist and
#                   used to sign the appcast; without it auto-update can't verify.
#   DRAFT           If 1, create the GitHub release as a draft (review before
#                   it goes public). Default 0 (published immediately).
#   PRERELEASE      If 1, mark the GitHub release as a pre-release.
#   REMOTE          Git remote to push the tag to. Default: origin.
#   RELEASE_BRANCH  Branch releases are cut from. Default: main. The script
#                   refuses to run anywhere else, so a release can't be tagged
#                   from a feature branch by accident. Override deliberately for
#                   a one-off release from elsewhere.
#   INTEGRATION_BRANCH
#                   Branch that must already be merged into RELEASE_BRANCH.
#                   Default: develop. Guards against releasing while finished
#                   work is still sitting on the integration branch.
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

die() { echo "✗ $*" >&2; exit 1; }

# ── Arguments ────────────────────────────────────────────────────────────────
[[ $# -eq 1 ]] || die "usage: $(basename "$0") <version>  (e.g. v1.2.0)"

RAW_VERSION="$1"
# Normalize: strip a leading v, then require strict MAJOR.MINOR.PATCH semver.
NUM_VERSION="${RAW_VERSION#v}"
[[ "$NUM_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "version must be semver MAJOR.MINOR.PATCH (got '${RAW_VERSION}')"
TAG="v${NUM_VERSION}"

REMOTE="${REMOTE:-origin}"
RELEASE_BRANCH="${RELEASE_BRANCH:-main}"
INTEGRATION_BRANCH="${INTEGRATION_BRANCH:-develop}"

# ── Preconditions ────────────────────────────────────────────────────────────
command -v gh  >/dev/null || die "gh (GitHub CLI) not found on PATH"
command -v git >/dev/null || die "git not found on PATH"

[[ -n "${SIGN_IDENTITY:-}" ]]  || die "SIGN_IDENTITY is required to publish a release (see RELEASING.md)"
[[ -n "${NOTARY_PROFILE:-}" ]] || die "NOTARY_PROFILE is required to publish a release (see RELEASING.md)"
[[ -n "${SPARKLE_PUBLIC_ED_KEY:-}" ]] || die "SPARKLE_PUBLIC_ED_KEY is required to publish a release (see RELEASING.md)"

gh auth status >/dev/null 2>&1 || die "gh is not authenticated — run 'gh auth login'"

# Working tree must be clean: the tag and the build must describe the same code.
[[ -z "$(git status --porcelain)" ]] \
    || die "working tree is dirty — commit or stash changes before releasing"

# The tag must be new, locally and on the remote.
if git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null; then
    die "tag ${TAG} already exists locally"
fi
if git ls-remote --exit-code --tags "$REMOTE" "refs/tags/${TAG}" >/dev/null 2>&1; then
    die "tag ${TAG} already exists on ${REMOTE}"
fi
if gh release view "$TAG" >/dev/null 2>&1; then
    die "a GitHub release ${TAG} already exists"
fi

# ── Branch invariant ─────────────────────────────────────────────────────────
# main is the release line: every commit on it is a published, tagged version,
# and it only ever moves via a --no-ff merge from develop. Releasing from
# anywhere else breaks that invariant silently, so check it before tagging —
# the cleanup trap below only covers failures *after* the tag exists.
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[[ "$CURRENT_BRANCH" == "$RELEASE_BRANCH" ]] \
    || die "releases are cut from ${RELEASE_BRANCH} (currently on '${CURRENT_BRANCH}')"

# The release branch must match the remote: the tag we push has to describe
# code others can actually fetch.
git fetch --quiet "$REMOTE" "$RELEASE_BRANCH" \
    || die "could not fetch ${RELEASE_BRANCH} from ${REMOTE}"
[[ "$(git rev-parse HEAD)" == "$(git rev-parse "${REMOTE}/${RELEASE_BRANCH}")" ]] \
    || die "${RELEASE_BRANCH} differs from ${REMOTE}/${RELEASE_BRANCH} — push or pull first"

# develop must be fully merged, or the release silently omits finished work.
if git rev-parse -q --verify "refs/remotes/${REMOTE}/${INTEGRATION_BRANCH}" >/dev/null; then
    git merge-base --is-ancestor "${REMOTE}/${INTEGRATION_BRANCH}" HEAD \
        || die "${REMOTE}/${INTEGRATION_BRANCH} is not merged into ${RELEASE_BRANCH} — merge it first (git merge --no-ff ${INTEGRATION_BRANCH})"
fi

# The previous tag anchors the changelog range (may be empty for a first release).
PREV_TAG="$(git describe --tags --abbrev=0 2>/dev/null || echo "")"

echo "▸ Releasing ${TAG}"
echo "  commit:   $(git rev-parse --short HEAD) ($(git rev-parse --abbrev-ref HEAD))"
echo "  previous: ${PREV_TAG:-<none, first release>}"
echo "  remote:   ${REMOTE}"
echo ""

# ── 1. Tag ───────────────────────────────────────────────────────────────────
echo "▸ tagging ${TAG}"
git tag -a "$TAG" -m "Release ${TAG}"

# From here on, failures should not leave a dangling local tag around.
cleanup_tag() {
    echo "✗ release failed — removing local tag ${TAG}" >&2
    git tag -d "$TAG" >/dev/null 2>&1 || true
}
trap cleanup_tag ERR

# ── 2. Push the tag ──────────────────────────────────────────────────────────
echo "▸ pushing ${TAG} to ${REMOTE}"
git push "$REMOTE" "$TAG"
# The tag is now on the remote; a later failure shouldn't silently delete it, so
# stop auto-removing the local tag once it's been pushed.
trap - ERR

# ── 3. Build the notarized DMG ───────────────────────────────────────────────
# Pin release.sh's VERSION to the tag we just cut so the bundle's
# CFBundleShortVersionString matches the release exactly.
echo "▸ building notarized DMG via scripts/release.sh"
VERSION="$NUM_VERSION" "$REPO_ROOT/scripts/release.sh"

DMG_PATH="$REPO_ROOT/dist/StrapiMenuBar-${NUM_VERSION}.dmg"
[[ -f "$DMG_PATH" ]] || die "expected DMG not found at ${DMG_PATH}"

# The Sparkle appcast must ship with the release so SUFeedURL's
# /releases/latest/download/appcast.xml resolves. release.sh writes it whenever
# SPARKLE_PUBLIC_ED_KEY is set (it is — required above).
APPCAST_PATH="$REPO_ROOT/dist/appcast.xml"
[[ -f "$APPCAST_PATH" ]] || die "expected appcast not found at ${APPCAST_PATH} — is the Sparkle private key in the keychain?"

# ── 4. Publish the GitHub release ────────────────────────────────────────────
# Notes come from scripts/changelog.sh, not `gh --generate-notes`: the latter
# emits a flat "What's Changed" PR list and leans on the compare link to explain
# the release. changelog.sh groups the commits into Added/Fixed/Changed and
# keeps the compare link as a footer.
echo "▸ building changelog"
NOTES_FILE="$(mktemp)"
trap 'rm -f "$NOTES_FILE"' EXIT
"$REPO_ROOT/scripts/changelog.sh" "$TAG" "$PREV_TAG" >"$NOTES_FILE" \
    || die "failed to generate the changelog"

echo "▸ creating GitHub release ${TAG}"
GH_ARGS=(release create "$TAG" "$DMG_PATH" "$APPCAST_PATH"
         --title "Strapi Menu Bar ${TAG}"
         --notes-file "$NOTES_FILE")

[[ "${DRAFT:-0}" == "1" ]]      && GH_ARGS+=(--draft)
[[ "${PRERELEASE:-0}" == "1" ]] && GH_ARGS+=(--prerelease)

gh "${GH_ARGS[@]}"

echo ""
echo "✓ Released ${TAG}"
echo "  DMG: ${DMG_PATH}"
gh release view "$TAG" --json url --jq '"  URL: " + .url' 2>/dev/null || true
