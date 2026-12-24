#!/usr/bin/env bash
# Checks a download against the build attestations GitHub keeps for the
# repository that released it: proof that the file was built by that
# repository's own GitHub Actions workflow. The GitHub CLI does the check.
# Only build provenance counts. The release attestations GitHub adds to
# immutable releases only say a file hasn't changed since it was published,
# and `gh attestation verify` doesn't accept them.
#
# Usage: attest.sh [options] <file> <owner/repo> <what the file is, for messages>
#
# Options:
#   --expected         the release should have build attestations (witr's do
#                      from 0.4.0 on), so none for this file means it may not
#                      be what the repository built: that fails in auto too
#   --tag <tag>        the release's tag. With --expected, a release published
#                      in the last few minutes is given time to be signed.
#   --workflow <path>  the workflow in the repository that must have signed
#                      the file, such as .github/workflows/release.yml
#   --ref <ref>        the git ref that workflow must have run for, such as
#                      refs/tags/v0.5.0
#
# Environment:
#   WITR_ATTESTATION  auto (the default), required or skip. auto checks when
#                     the file has attestations, or should have them
#                     (--expected), and fails when the check fails; when the
#                     check can't run here (no GitHub CLI, no answer from
#                     GitHub's API) it says so and goes on. required fails
#                     unless the check passes. skip doesn't check.
#   WITR_TOKEN        for the lookups and for the GitHub CLI, sent only to github.com
#   SETUP_WITR_SIGNING_WINDOW, SETUP_WITR_SIGNING_POLL
#                     for tests: how long after a release is published its
#                     signing may still be running (600 seconds), and how
#                     often to look again meanwhile (20 seconds)
set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

expected=0 tag='' workflow='' ref=''
while [ $# -gt 0 ]; do
  case $1 in
    --expected) expected=1 && shift ;;
    --tag) tag=$2 && shift 2 ;;
    --workflow) workflow=$2 && shift 2 ;;
    --ref) ref=$2 && shift 2 ;;
    -*) fail "attest.sh: unknown option $1" ;;
    *) break ;;
  esac
done
[ $# -eq 3 ] || fail "usage: attest.sh [options] <file> <owner/repo> <what the file is>"
file=$1
repo=$2
what=$3

mode=$(lower "${WITR_ATTESTATION:-auto}")
case $mode in
  auto | required) ;;
  skip)
    echo "Attestation check skipped"
    exit 0
    ;;
  *) fail "invalid attestation '${WITR_ATTESTATION:-}': use auto, required or skip" ;;
esac

built_by="$repo's GitHub Actions"
[ -z "$workflow" ] || built_by="$repo's ${workflow##*/} workflow"

# Attestations exist but can't be checked here: a failure when they're
# required, a notice otherwise.
unchecked() {
  [ "$mode" = required ] && fail "$1"
  annotate notice "$1; checked against SHA256SUMS only"
  exit 0
}

need_sha256
digest=$(sha256 "$file")
body=$(mktemp "$(temp_dir)/attestations.XXXXXX")
trap 'rm -f "$body"' EXIT

# Succeeds when the file has build provenance in the repository's records.
attested() {
  local code
  code=$(api "https://api.github.com/repos/$repo/attestations/sha256:$digest?predicate_type=provenance" "$body")
  case $code in
    200) grep -q '"repository_id"' "$body" ;;
    404) return 1 ;;
    *) unchecked "couldn't look up the build attestations for $what (HTTP $code)" ;;
  esac
}

# When the release was published, in seconds since 1970; nothing when that
# can't be found out.
published() {
  local ts=''
  [ -n "$tag" ] || return 0
  if [ "$(api "https://api.github.com/repos/$repo/releases/tags/$tag" "$body")" = 200 ]; then
    ts=$(sed -n 's/.*"published_at"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$body" | sed -n 1p)
  fi
  [ -n "$ts" ] || return 0
  # BSD date (macOS) first: GNU date refuses -j, while BSD date's -d means
  # something else.
  date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$ts" +%s 2>/dev/null || date -u -d "$ts" +%s 2>/dev/null || true
}

if ! attested; then
  if [ "$expected" = 0 ]; then
    [ "$mode" = required ] && fail "$what has no build attestations"
    echo "$what has no build attestations; checked against SHA256SUMS only"
    exit 0
  fi
  # A release that came out minutes ago may still be being signed. witr's
  # are signed before they're published from 0.5.0 on; 0.4.0 was signed just
  # after.
  window=${SETUP_WITR_SIGNING_WINDOW:-600}
  poll=${SETUP_WITR_SIGNING_POLL:-20}
  at=$(published)
  found=0
  while [ -n "$at" ] && [ $(($(date +%s) - at)) -lt "$window" ]; do
    echo "$what has no build attestations yet, but its release came out $(($(date +%s) - at)) seconds ago and may still be being signed. Looking again in $poll seconds."
    sleep "$poll"
    if attested; then
      found=1
      break
    fi
  done
  [ "$found" = 1 ] ||
    fail "$what has no build attestations, but its release should have them, so it may not be the file $built_by built. If $repo hasn't finished signing this release, pin version to an earlier release for now."
fi

[ "${GITHUB_SERVER_URL:-https://github.com}" = https://github.com ] ||
  unchecked "$what has build attestations, but they're checked only on github.com"
if ! command -v gh >/dev/null 2>&1 || ! gh attestation --help >/dev/null 2>&1; then
  unchecked "$what has build attestations, but the GitHub CLI (gh) isn't installed to check them"
fi
token_allowed || unchecked "$what has build attestations, but checking them needs the token input"

args=(--repo "$repo")
[ -z "$workflow" ] || args+=(--signer-workflow "$repo/$workflow")
[ -z "$ref" ] || args+=(--source-ref "$ref")
if [ -n "$workflow$ref" ]; then
  # Read whole, not piped to grep -q: grep stopping at the first match can
  # cut gh off mid-write, and pipefail would count that as gh failing.
  help=$(gh attestation verify --help 2>&1) || true
  case $help in
    *--source-ref*) ;;
    *) unchecked "$what has build attestations, but this GitHub CLI is too old to check which workflow made them (it needs --signer-workflow and --source-ref)" ;;
  esac
fi

on=''
[ -z "$ref" ] || on=" for ${ref#refs/*/}"
if out=$(GH_TOKEN=$WITR_TOKEN gh attestation verify "$file" "${args[@]}" 2>&1); then
  echo "Attestation OK: $what was built by $built_by$on"
else
  printf '%s\n' "$out"
  fail "$what failed its build attestation check: gh couldn't confirm that $built_by built it$on (gh's output is above). That happens when it isn't the file that workflow built, and also when gh can't reach GitHub or Sigstore. Set attestation: skip to install without the check."
fi
