# shellcheck shell=bash
# Shared by the setup-witr scripts, which source it. Written for bash 3.2
# too, the bash that macOS ships.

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

# The runner's temporary folder, in the form Git Bash's tools want on Windows.
temp_dir() {
  local t=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
  if [ "${RUNNER_OS:-}" = Windows ]; then
    t=$(cygpath -u "$t")
  fi
  printf '%s' "$t"
}

# Fails unless sha256 below can work. Call it outside $(...), where a failure
# would be captured rather than shown.
need_sha256() {
  command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1 ||
    fail "neither sha256sum nor shasum is installed, so downloads can't be checked: add one to the runner, or to the job's container image"
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{ print $1 }'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{ print $1 }'
  else
    fail "neither sha256sum nor shasum is installed, so downloads can't be checked"
  fi
}

# Whether WITR_TOKEN may be sent: a GitHub Enterprise Server token isn't valid
# on github.com, so it's sent only from github.com.
token_allowed() {
  [ -n "${WITR_TOKEN:-}" ] && [ "${GITHUB_SERVER_URL:-https://github.com}" = https://github.com ]
}

# api <url> <file>: GETs url from the GitHub API into file and prints the HTTP
# status, 000 when it couldn't be reached. The token goes to curl through
# stdin, never the command line, so it doesn't show in the process list; a
# refused token is retried without it.
api() {
  local url=$1 out=$2 code=000
  if token_allowed; then
    code=$(printf 'Authorization: Bearer %s\n' "$WITR_TOKEN" |
      curl -sSL --retry 3 --retry-delay 2 --connect-timeout 30 -H @- \
        -H 'Accept: application/vnd.github+json' -o "$out" -w '%{http_code}' "$url" 2>/dev/null) || code=000
    case $code in
      2?? | 404) echo "$code"; return 0 ;;
    esac
  fi
  code=$(curl -sSL --retry 3 --retry-delay 2 --connect-timeout 30 \
    -H 'Accept: application/vnd.github+json' -o "$out" -w '%{http_code}' "$url" 2>/dev/null) || code=000
  echo "$code"
}
