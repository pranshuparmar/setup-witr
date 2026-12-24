#!/usr/bin/env bash
# Installs a witr release on a GitHub Actions runner: picks the asset for the
# runner's OS and CPU, checks it against the release's SHA256SUMS and build
# attestations, puts it in the tool cache and adds that folder to PATH. It
# only installs: it runs witr only as `witr --version`, to check the binary,
# never with sudo, and changes nothing else on the machine.
#
# Inputs come from the environment:
#   WITR_VERSION      a release such as 0.4.0 or v0.4.0, or latest (the default)
#   WITR_ATTESTATION  auto, required or skip (see attest.sh)
#   WITR_TOKEN        for the GitHub API, sent only to github.com
set -euo pipefail
here=$(dirname "${BASH_SOURCE[0]}")
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"

repo=pranshuparmar/witr
# Overridable so the self-test can serve a tampered release.
base_url=${SETUP_WITR_BASE_URL:-https://github.com/$repo/releases/download}
# witr's release workflow signs each release from this one on.
attested_from=0.4.0

# at_least <version> <version>: whether the first is the second or later,
# going by their numbers only.
at_least() {
  local a=${1%%-*} b=${2%%-*} i x y
  for i in 1 2 3; do
    x=$(printf '%s' "$a" | cut -d. -f"$i")
    y=$(printf '%s' "$b" | cut -d. -f"$i")
    [ "$x" -gt "$y" ] && return 0
    [ "$x" -lt "$y" ] && return 1
  done
  return 0
}

# Sets tag to the latest release's tag.
find_latest() {
  local body url=''
  tag=''
  body=$(mktemp "$(temp_dir)/latest.XXXXXX")
  if [ "$(api "https://api.github.com/repos/$repo/releases/latest" "$body")" = 200 ]; then
    # sed -n 1p, not head: it reads to the end, so nothing is cut off
    # mid-write for pipefail to see as a failure.
    tag=$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$body" | sed -n 1p)
  fi
  rm -f "$body"
  if [ -z "$tag" ]; then
    # Without the API (rate limits, a proxy), the releases page still
    # redirects to the latest tag.
    url=$(fetch -I -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") || url=''
    case $url in
      */releases/tag/*) tag=${url##*/} ;;
    esac
  fi
  [ -n "$tag" ] || fail "couldn't look up witr's latest release; set the version input to a release such as 0.4.0"
}

if [ -z "${GITHUB_PATH:-}" ] || [ -z "${GITHUB_OUTPUT:-}" ]; then
  fail "GITHUB_PATH and GITHUB_OUTPUT aren't set: run this as a step of a GitHub Actions workflow"
fi
command -v curl >/dev/null 2>&1 ||
  fail "curl isn't installed, and setup-witr needs it to download witr: add it to the runner, or to the job's container image"
need_sha256

# The report action counts what the job starts from here on.
if [ -n "${GITHUB_ENV:-}" ] && [ -z "${SETUP_WITR_STARTED:-}" ]; then
  echo "SETUP_WITR_STARTED=$(date +%s)" >>"$GITHUB_ENV"
fi

case ${RUNNER_OS:-} in
  Linux) os=linux ;;
  macOS) os=darwin ;;
  Windows) os=windows ;;
  *) fail "unsupported runner OS '${RUNNER_OS:-}': setup-witr runs on Linux, macOS and Windows runners. For FreeBSD, see https://github.com/pranshuparmar/setup-witr#use-witr-on-freebsd" ;;
esac
case ${RUNNER_ARCH:-} in
  X64) arch=amd64 ;;
  ARM64) arch=arm64 ;;
  *) fail "unsupported runner architecture '${RUNNER_ARCH:-}': setup-witr runs on 64-bit runners (X64 and ARM64)" ;;
esac

cache=${RUNNER_TOOL_CACHE:-$(temp_dir)}
if [ "$os" = windows ]; then
  cache=$(cygpath -u "$cache")
fi

requested=${WITR_VERSION:-}
requested=${requested#"${requested%%[![:space:]]*}"}
requested=${requested%"${requested##*[![:space:]]}"}
if [ -z "$requested" ] || [ "$(lower "$requested")" = latest ]; then
  find_latest
  version=${tag#v}
else
  version=${requested#[vV]}
fi
if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  fail "invalid version '$requested': use a release such as 0.4.0 or v0.4.0, or latest"
fi
tag=v$version
case $(lower "${WITR_ATTESTATION:-auto}") in
  auto | required | skip) ;;
  *) fail "invalid attestation '${WITR_ATTESTATION:-}': use auto, required or skip" ;;
esac

asset=witr-$os-$arch
exe=witr
if [ "$os" = windows ]; then
  asset=$asset.zip
  exe=witr.exe
fi

work=$(mktemp -d "$(temp_dir)/setup-witr.XXXXXX")
trap 'rm -rf "$work"' EXIT

echo "Downloading $asset from witr $tag"
fetch -o "$work/$asset" "$base_url/$tag/$asset" ||
  fail "couldn't download $asset from witr $tag: check that the release exists (https://github.com/$repo/releases)"
fetch -o "$work/SHA256SUMS" "$base_url/$tag/SHA256SUMS" ||
  fail "couldn't download SHA256SUMS from witr $tag"

expected=$(awk -v a="$asset" '{ sub(/\r$/, "") } $2 == a || $2 == "*" a { print $1; exit }' "$work/SHA256SUMS")
[ -n "$expected" ] || fail "witr $tag's SHA256SUMS has no entry for $asset"
actual=$(sha256 "$work/$asset")
if [ "$(lower "$actual")" != "$(lower "$expected")" ]; then
  fail "checksum mismatch for $asset from witr $tag: SHA256SUMS says $expected, the download is $actual. Nothing was installed."
fi
echo "Checksum OK: $actual"

attest=(--tag "$tag" --ref "refs/tags/$tag" --workflow .github/workflows/release.yml)
if at_least "$version" "$attested_from"; then
  attest+=(--expected)
fi
bash "$here/attest.sh" "${attest[@]}" "$work/$asset" "$repo" "witr $tag's $asset" || exit 1

if [ "$os" = windows ]; then
  # Windows' own tar reads zip files. unzip is only the fallback: GitHub's
  # Windows images stopped having it in December 2026, with Git for Windows
  # 2.56.1.windows.2.
  systar=$(cygpath -S)/tar.exe
  mkdir -p "$work/unpacked"
  if [ -x "$systar" ]; then
    "$systar" -xf "$(cygpath -w "$work/$asset")" -C "$(cygpath -w "$work/unpacked")" "$exe" ||
      fail "couldn't unpack $exe from $asset"
  elif command -v unzip >/dev/null 2>&1; then
    unzip -q -o "$work/$asset" "$exe" -d "$work/unpacked" ||
      fail "couldn't unpack $exe from $asset"
  else
    fail "unpacking $asset needs Windows' own tar.exe, which Windows 10 and Windows Server 2019 and later include, or unzip"
  fi
  bin=$work/unpacked/$exe
else
  bin=$work/$asset
fi
chmod +x "$bin"

reported=$("$bin" --version 2>&1 | tr -d '\r') ||
  fail "witr $tag didn't run on this runner, so nothing was installed: $reported"
installed=$(printf '%s\n' "$reported" | awk 'NR == 1 { print $2 }')
installed=${installed#v}
if [ "$installed" != "$version" ]; then
  annotate warning "witr $tag reports its version as: $reported"
  [[ $installed =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || installed=$version
fi

dir=$cache/witr/$version/$(lower "$RUNNER_ARCH")
mkdir -p "$dir"
mv -f "$bin" "$dir/$exe"

native=$dir
if [ "$os" = windows ]; then
  native=$(cygpath -w "$dir")
fi
echo "$native" >>"$GITHUB_PATH"
{
  echo "version=$installed"
  echo "path=$native"
} >>"$GITHUB_OUTPUT"
echo "Installed $reported in $native"
