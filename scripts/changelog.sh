#!/usr/bin/env bash
#
# changelog.sh — build the release-notes body for a GitHub release.
#
# Prints Markdown on stdout: commit subjects between two refs, grouped into
# sections, with PR numbers linkified and a contributors line at the end.
#
# Why not `gh --generate-notes`: that lists every merged PR under one flat
# "What's Changed" heading and leans on the compare link to say what actually
# happened. This repo writes imperative, human-readable subjects ("Add …",
# "Fix …") precisely so they read as changelog lines — so classify on that
# leading verb and use the subject verbatim.
#
# Usage:
#   scripts/changelog.sh <to-ref> [from-ref]
#
# Arguments:
#   <to-ref>    The ref being released, e.g. v1.2.0 (or HEAD).
#   [from-ref]  Exclusive lower bound, normally the previous tag. Omit for a
#               first release — the whole history is summarized instead.
#
# Environment variables:
#   REPO        owner/name used to build compare links. Default: derived from
#               the origin remote, falling back to giu1io/strapi-menubar.
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

[[ $# -ge 1 ]] || { echo "usage: $(basename "$0") <to-ref> [from-ref]" >&2; exit 1; }

TO_REF="$1"
FROM_REF="${2:-}"

# Derive owner/name from the remote so the links keep working if the repo moves.
if [[ -z "${REPO:-}" ]]; then
    ORIGIN_URL="$(git config --get remote.origin.url 2>/dev/null || echo "")"
    # Handles both git@github.com:owner/name.git and https://github.com/owner/name.git
    REPO="$(sed -E 's#^.*github\.com[:/]##; s#\.git$##' <<<"$ORIGIN_URL")"
    [[ "$REPO" == */* ]] || REPO="giu1io/strapi-menubar"
fi

# The commit range. A missing from-ref means "everything up to here" (first release).
if [[ -n "$FROM_REF" ]]; then
    RANGE="${FROM_REF}..${TO_REF}"
else
    RANGE="$TO_REF"
fi

# Merge commits restate their branch's work, so --no-merges would drop squashed
# PRs on a rebase workflow but keep them here. This repo squash-merges PRs onto
# develop and then --no-ff merges develop into main, so the release range
# contains both the real commits and a merge commit that duplicates them.
# Excluding merges keeps each change listed exactly once.
SUBJECTS="$(git log --no-merges --reverse --format='%s' "$RANGE" 2>/dev/null || true)"

# ── Classify ─────────────────────────────────────────────────────────────────
# Group on the leading verb of the imperative subject. Anything that doesn't
# match a known verb lands in "Changed" rather than being dropped — a changelog
# that silently omits a commit is worse than one with a vague heading.
added=()      # Add, Introduce, Support
fixed=()      # Fix, Correct, Prevent, Repair
changed=()    # everything else, incl. Change/Update/Improve/Refactor/Rename
removed=()    # Remove, Drop, Delete
docs=()       # Document, Doc(s)

format_line() {
    local subject="$1"
    # Drop the leading verb when it just restates the section heading — under
    # "## Fixed", "Fix stop confirmation…" reads as a stutter, while
    # "Stop confirmation…" reads as a changelog entry. Only the verbs that
    # chose the section are stripped; the rest of the subject is used verbatim.
    local stripped
    stripped="$(sed -E 's/^(Add|Introduce|Fix|Correct|Repair|Remove|Drop|Delete|Document) +//' <<<"$subject")"
    # Re-capitalize, since removing the verb promotes a lowercase word to the
    # front. Done with parameter expansion, not sed: \U is a GNU extension and
    # BSD sed (the macOS default) emits a literal "U" instead.
    stripped="$(tr '[:lower:]' '[:upper:]' <<<"${stripped:0:1}")${stripped:1}"
    # Linkify the trailing PR reference GitHub's squash-merge appends, so "(#2)"
    # becomes a real link instead of plain text.
    sed -E "s@\(#([0-9]+)\)@([#\1](https://github.com/${REPO}/pull/\1))@g" <<<"$stripped"
}

while IFS= read -r subject; do
    [[ -n "$subject" ]] || continue
    line="$(format_line "$subject")"
    case "$subject" in
        Add*|add*|Introduce*|Support*)            added+=("$line") ;;
        Fix*|fix*|Correct*|Prevent*|Repair*)      fixed+=("$line") ;;
        Remove*|Drop*|Delete*)                    removed+=("$line") ;;
        Document*|Docs:*|Doc:*)                   docs+=("$line") ;;
        *)                                        changed+=("$line") ;;
    esac
done <<<"$SUBJECTS"

emit_section() {
    local title="$1"; shift
    # Bash 3.2 (system bash on macOS) errors on "${arr[@]}" when the array is
    # empty under set -u, so the count is checked before expanding.
    [[ $# -gt 0 ]] || return 0
    echo "## ${title}"
    local item
    for item in "$@"; do
        echo "- ${item}"
    done
    echo ""
}

# ── Body ─────────────────────────────────────────────────────────────────────
emit_section "Added"   ${added[@]+"${added[@]}"}
emit_section "Fixed"   ${fixed[@]+"${fixed[@]}"}
emit_section "Changed" ${changed[@]+"${changed[@]}"}
emit_section "Removed" ${removed[@]+"${removed[@]}"}
emit_section "Documentation" ${docs[@]+"${docs[@]}"}

# An empty range shouldn't produce an empty release body.
if [[ -z "$SUBJECTS" ]]; then
    echo "No changes recorded since ${FROM_REF:-the start of the project}."
    echo ""
fi

# ── Contributors ─────────────────────────────────────────────────────────────
# Commit authors plus Co-authored-by trailers, minus the Claude co-author line
# (a tool, not a contributor to thank). Names are used rather than handles:
# git has no reliable mapping from an email to a GitHub username.
CONTRIBUTORS="$(
    {
        git log --no-merges --format='%aN' "$RANGE" 2>/dev/null || true
        git log --no-merges --format='%(trailers:key=Co-authored-by,valueonly)' "$RANGE" 2>/dev/null \
            | sed -E 's/ *<[^>]*>//' || true
    } | sed -E 's/^ +| +$//g' \
      | grep -v '^$' \
      | grep -viE '^claude( opus.*)?$' \
      | sort -u
)"

if [[ -n "$CONTRIBUTORS" ]]; then
    echo "## Contributors"
    echo ""
    echo "Thanks to $(paste -sd '|' - <<<"$CONTRIBUTORS" | sed 's/|/, /g; s/\(.*\), /\1 and /') for this release."
    echo ""
fi

# ── Compare link ─────────────────────────────────────────────────────────────
# Kept as a footer, not as the changelog itself: useful for the full diff, but
# it is no longer standing in for the notes.
if [[ -n "$FROM_REF" ]]; then
    echo "**Full changelog**: [\`${FROM_REF}...${TO_REF}\`](https://github.com/${REPO}/compare/${FROM_REF}...${TO_REF})"
fi

# Explicit success: this is the last statement, so a false final condition would
# otherwise become the script's exit status and abort the caller under set -e —
# after publish-release.sh has already pushed the tag.
exit 0
