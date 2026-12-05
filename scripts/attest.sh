#!/usr/bin/env bash
# Checks a download against the build attestations GitHub keeps for the
# repository that released it: proof that the file was built by that
# repository's own GitHub Actions workflow. The GitHub CLI does the check.
# Only build provenance counts. The release attestations GitHub adds to
# immutable releases only say a file hasn't changed since it was published,
# and `gh attestation verify` doesn't accept them.
#
# Usage: attest.sh <file> <owner/repo> <what the file is, for messages>
#
# Environment:
#   WITR_ATTESTATION  auto (the default) checks when the release has
#                     attestations and the GitHub CLI is there, and otherwise
#                     says so and goes on; required fails unless the check
#                     passes; skip doesn't check
#   WITR_TOKEN        for the lookup and for the GitHub CLI, sent only to github.com
set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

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

# Nothing to check: a failure when attestations are required, a log line otherwise.
absent() {
  [ "$mode" = required ] && fail "$1"
  echo "$1; checked against SHA256SUMS only"
  exit 0
}

# Attestations exist but can't be checked here: a failure when they're
# required, a notice otherwise.
unchecked() {
  [ "$mode" = required ] && fail "$1"
  annotate notice "$1; checked against SHA256SUMS only"
  exit 0
}

digest=$(sha256 "$file")
body=$(mktemp "$(temp_dir)/attestations.XXXXXX")
trap 'rm -f "$body"' EXIT
code=$(api "https://api.github.com/repos/$repo/attestations/sha256:$digest?predicate_type=provenance" "$body")
case $code in
  200) grep -q '"repository_id"' "$body" || absent "$what has no build attestations" ;;
  404) absent "$what has no build attestations" ;;
  *) unchecked "couldn't look up the build attestations for $what (HTTP $code)" ;;
esac

[ "${GITHUB_SERVER_URL:-https://github.com}" = https://github.com ] ||
  unchecked "$what has build attestations, but they're checked only on github.com"
if ! command -v gh >/dev/null 2>&1 || ! gh attestation --help >/dev/null 2>&1; then
  unchecked "$what has build attestations, but the GitHub CLI (gh) isn't installed to check them"
fi
token_allowed || unchecked "$what has build attestations, but checking them needs the token input"

if out=$(GH_TOKEN=$WITR_TOKEN gh attestation verify "$file" --repo "$repo" 2>&1); then
  echo "Attestation OK: $what was built by $repo's GitHub Actions"
else
  printf '%s\n' "$out"
  fail "$what failed its build attestation check: it doesn't match what $repo's GitHub Actions built"
fi
