#!/usr/bin/env bash
# Installs a witr release on a GitHub Actions runner: picks the asset for the
# runner's OS and CPU, checks it against the release's SHA256SUMS, puts it in
# the tool cache and adds that folder to PATH. It only installs: it never runs
# witr with sudo or changes anything else on the machine.
#
# Inputs come from the environment:
#   WITR_VERSION  a release such as 0.4.0 or v0.4.0, or latest (the default)
#   WITR_TOKEN    used only to look up the latest release on github.com
#
# Written for bash 3.2 too, the bash that macOS ships.
set -euo pipefail

repo=pranshuparmar/witr
# Overridable so the self-test can serve a tampered release.
base_url=${SETUP_WITR_BASE_URL:-https://github.com/$repo/releases/download}

# Prints an annotation; workflow commands need %, CR and LF escaped.
annotate() {
  local level=$1 msg=$2
  msg=${msg//'%'/%25}
  msg=${msg//$'\r'/%0D}
  msg=${msg//$'\n'/%0A}
  echo "::$level title=setup-witr::$msg"
}

fail() {
  annotate error "$*"
  exit 1
}

fetch() {
  curl -fsSL --retry 3 --retry-delay 2 --retry-connrefused --connect-timeout 30 "$@"
}

lower() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

# Sets tag to the latest release's tag.
find_latest() {
  local api=https://api.github.com/repos/$repo/releases/latest json='' url=''
  tag=''
  # A GitHub Enterprise Server token isn't valid on github.com, so the token is
  # sent only from github.com. It goes through stdin, never the command line,
  # so it doesn't show in the process list.
  if [ -n "${WITR_TOKEN:-}" ] && [ "${GITHUB_SERVER_URL:-https://github.com}" = https://github.com ]; then
    json=$(printf 'Authorization: Bearer %s\n' "$WITR_TOKEN" |
      fetch -H @- -H 'Accept: application/vnd.github+json' "$api" 2>/dev/null) || {
      json=''
      echo "Looking up the latest release with the token failed; trying without it"
    }
  fi
  if [ -z "$json" ]; then
    json=$(fetch -H 'Accept: application/vnd.github+json' "$api") || json=''
  fi
  tag=$(printf '%s\n' "$json" |
    sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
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

case ${RUNNER_OS:-} in
  Linux) os=linux ;;
  macOS) os=darwin ;;
  Windows) os=windows ;;
  *) fail "unsupported runner OS '${RUNNER_OS:-}': witr's releases cover Linux, macOS and Windows runners" ;;
esac
case ${RUNNER_ARCH:-} in
  X64) arch=amd64 ;;
  ARM64) arch=arm64 ;;
  *) fail "unsupported runner architecture '${RUNNER_ARCH:-}': witr's releases cover 64-bit runners (X64 and ARM64)" ;;
esac

temp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
cache=${RUNNER_TOOL_CACHE:-$temp}
if [ "$os" = windows ]; then
  # The runner passes Windows paths; Git Bash's own tools want POSIX ones.
  temp=$(cygpath -u "$temp")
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

asset=witr-$os-$arch
exe=witr
if [ "$os" = windows ]; then
  asset=$asset.zip
  exe=witr.exe
fi

work=$(mktemp -d "$temp/setup-witr.XXXXXX")
trap 'rm -rf "$work"' EXIT

echo "Downloading $asset from witr $tag"
fetch -o "$work/$asset" "$base_url/$tag/$asset" ||
  fail "couldn't download $asset from witr $tag: check that the release exists (https://github.com/$repo/releases)"
fetch -o "$work/SHA256SUMS" "$base_url/$tag/SHA256SUMS" ||
  fail "couldn't download SHA256SUMS from witr $tag"

expected=$(awk -v a="$asset" '{ sub(/\r$/, "") } $2 == a || $2 == "*" a { print $1; exit }' "$work/SHA256SUMS")
[ -n "$expected" ] || fail "witr $tag's SHA256SUMS has no entry for $asset"
if command -v sha256sum >/dev/null 2>&1; then
  actual=$(sha256sum "$work/$asset" | awk '{ print $1 }')
elif command -v shasum >/dev/null 2>&1; then
  actual=$(shasum -a 256 "$work/$asset" | awk '{ print $1 }')
else
  fail "neither sha256sum nor shasum is installed, so the download can't be checked"
fi
if [ "$(lower "$actual")" != "$(lower "$expected")" ]; then
  fail "checksum mismatch for $asset from witr $tag: SHA256SUMS says $expected, the download is $actual. Nothing was installed."
fi
echo "Checksum OK: $actual"

if [ "$os" = windows ]; then
  command -v unzip >/dev/null 2>&1 || fail "unzip is needed to unpack $asset"
  unzip -q -o "$work/$asset" "$exe" -d "$work/unpacked" ||
    fail "couldn't unpack $exe from $asset"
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
