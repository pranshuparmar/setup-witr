#!/usr/bin/env bash
# Runs the scripts against stand-ins for witr, curl and gh, for what no real
# runner shows: witr's answers on macOS when other users' sockets are hidden,
# witr failing, attestations that are missing, late or rejected, and inputs
# the self-test's real runs don't use. Written for bash 3.2 too; the scripts
# run with the bash that runs this.
#
# Usage: bash tests/stubs.sh
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
[ "${RUNNER_OS:-}" != Windows ] || tmp=$(cygpath -u "$tmp")
work=$(mktemp -d "$tmp/stubs.XXXXXX")
trap 'rm -rf "$work"' EXIT
failures=0
name=''

bad() {
  echo "::error title=stubs::$name: $1"
  failures=$((failures + 1))
}

# run <name> <want exit> <script> [VAR=value...] [-- args...]: runs a script
# with the stand-ins first on PATH and its outputs in $work. The log is shown
# with its annotations defused, since the expected ones would look real.
run() {
  local want=$2 script=$3 code vars args
  name=$1
  shift 3
  vars=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    vars+=("$1")
    shift
  done
  [ $# -eq 0 ] || shift
  args=("$@")
  : >"$work/output"
  : >"$work/summary"
  : >"$work/path"
  : >"$work/env"
  : >"$work/witr/calls"
  : >"$work/web/gh-calls"
  set +e
  env PATH="$work/bin:$PATH" RUNNER_OS=Linux RUNNER_ARCH=X64 RUNNER_TEMP="$work/tmp" RUNNER_TOOL_CACHE="$work/cache" \
    GITHUB_OUTPUT="$work/output" GITHUB_STEP_SUMMARY="$work/summary" GITHUB_PATH="$work/path" GITHUB_ENV="$work/env" \
    GITHUB_SERVER_URL=https://github.com SETUP_WITR_STARTED=$(($(date +%s) - 60)) WITR_TOKEN=stub-token \
    STUB_WITR="$work/witr" STUB_WEB="$work/web" ${vars[@]+"${vars[@]}"} \
    "$BASH" "$root/scripts/$script" ${args[@]+"${args[@]}"} >"$work/log" 2>&1
  code=$?
  set -e
  echo "--- $name"
  sed 's/^::/(expected) ::/' "$work/log"
  [ "$code" = "$want" ] || bad "exited $code, expected $want"
}
output_is() {
  grep -qx "$1=$2" "$work/output" || bad "expected output $1=$2, got '$(grep "^$1=" "$work/output" || true)'"
}
log_has() {
  grep -qiE -- "$1" "$work/log" || bad "the log doesn't say '$1'"
}
log_lacks() {
  ! grep -qiE -- "$1" "$work/log" || bad "the log says '$1'"
}
summary_has() {
  grep -qiE -- "$1" "$work/summary" || bad "the summary doesn't say '$1'"
}
calls_have() {
  grep -qE -- "$1" "$2" || bad "no call matched '$1': $(tr '\n' ';' <"$2")"
}
calls_lack() {
  ! grep -qE -- "$1" "$2" || bad "a call matched '$1': $(tr '\n' ';' <"$2")"
}

mkdir -p "$work/bin" "$work/witr" "$work/web/files" "$work/cache" "$work/tmp"

# witr, answering from the files in $STUB_WITR: port-<n>.out and .code,
# all.out, .err and .code, and the same for listening.
cat >"$work/bin/witr" <<'EOF'
#!/usr/bin/env bash
d=$STUB_WITR
case ${1:-} in
  --version) cat "$d/version" ;;
  --port)
    cat "$d/port-$2.out"
    exit "$(cat "$d/port-$2.code")"
    ;;
  --pid)
    if [ -f "$d/pid-chain" ]; then sed "s/SELF/$2/" "$d/pid-chain"; else echo "bash (pid $2)"; fi
    ;;
  all)
    printf '%s\n' "$*" >>"$d/calls"
    k=all
    case " $* " in
      *" --listening "*) k=listening ;;
    esac
    cat "$d/$k.out" 2>/dev/null
    cat "$d/$k.err" >&2 2>/dev/null
    exit "$(cat "$d/$k.code" 2>/dev/null || echo 0)"
    ;;
  *) exit 4 ;;
esac
EOF

# curl, answering from $STUB_WEB: attestation lookups take their HTTP codes
# from the lines of attestations in turn (the last one repeats), a release's
# publish time comes from published_at, and other URLs are files/<name>.
cat >"$work/bin/curl" <<'EOF'
#!/usr/bin/env bash
d=$STUB_WEB
out=/dev/stdout format='' url='' failing=0
while [ $# -gt 0 ]; do
  case $1 in
    -o) out=$2 && shift 2 ;;
    -w) format=$2 && shift 2 ;;
    -H)
      [ "$2" != @- ] || cat >/dev/null
      shift 2
      ;;
    --retry | --retry-delay | --connect-timeout | --max-time) shift 2 ;;
    -f*) failing=1 && shift ;;
    -*) shift ;;
    *) url=$1 && shift ;;
  esac
done
case $url in
  */attestations/sha256:*)
    code=$(head -n 1 "$d/attestations")
    if [ "$(wc -l <"$d/attestations")" -gt 1 ]; then
      tail -n +2 "$d/attestations" >"$d/attestations.next"
      mv "$d/attestations.next" "$d/attestations"
    fi
    if [ "$code" = 200 ]; then
      echo '{"attestations":[{"repository_id":1,"bundle":null}]}' >"$out"
    else
      echo '{"message":"Not Found"}' >"$out"
    fi
    ;;
  */releases/tags/*)
    code=200
    printf '{"tag_name":"%s","published_at":"%s"}\n' "${url##*/}" "$(cat "$d/published_at")" >"$out"
    ;;
  *)
    if [ -f "$d/files/${url##*/}" ]; then
      code=200
      cat "$d/files/${url##*/}" >"$out"
    else
      code=404
    fi
    ;;
esac
case $format in
  *http_code*) printf '%s' "$code" ;;
esac
[ "$failing" = 0 ] || [ "$code" -lt 400 ] || exit 22
EOF

# gh: verify exits with gh-verify-code (0 when there's none), and its help
# is gh-verify-help when that exists.
cat >"$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
d=$STUB_WEB
printf '%s\n' "$*" >>"$d/gh-calls"
case "$*" in
  "attestation --help") exit 0 ;;
  "attestation verify --help")
    if [ -f "$d/gh-verify-help" ]; then cat "$d/gh-verify-help"; else echo '--signer-workflow --source-ref'; fi
    ;;
  "attestation verify "*)
    [ ! -f "$d/gh-verify-code" ] || { echo "stub gh: verification failed"; exit "$(cat "$d/gh-verify-code")"; }
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$work/bin/witr" "$work/bin/curl" "$work/bin/gh"

# iso <seconds since 1970>: that time as GitHub's API writes it.
iso() {
  date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ
}
now() {
  date +%s
}

# --- The report's ports ---

echo 'witr v0.4.0 (commit stub, built today)' >"$work/witr/version"
port() {
  printf '%s\n' "$2" >"$work/witr/port-$1.out"
  echo "$3" >"$work/witr/port-$1.code"
}
port 7001 'A socket was found for the port, but the owning process could not be detected.' 3
port 7002 "Error: socket found but owning process not detected; it belongs to root (try sudo)" 3
port 7003 "Error: no process of yours is listening on port 7003, and other users' sockets are hidden from witr (try sudo)" 3
port 7004 'Error: invalid port' 4
port 7005 'Error: internal error' 5
port 7006 'Target      : nginx' 1
port 7007 'No process is listening on port 7007' 2
port 7008 'Error: socket found but owning process not detected (no process on this system holds it)' 2
port 7009 'no process listening on port 7009; a closed connection still holds it (TIME_WAIT)

No matching process or service found. Please check your query or try a different name/port/PID.' 2

run "a socket witr found but whose owner it can't see" 1 report.sh WITR_PORTS='7001 7002' WITR_LEFT_RUNNING=false WITR_FAIL_ON=busy
output_is busy 2
log_has '== Port 7001: in use by a process hidden from this user'
log_has '2 of the ports checked are in use \(fail-on: busy\)'

run "macOS hiding other users' sockets" 0 report.sh WITR_PORTS='7003 7007' WITR_LEFT_RUNNING=false
output_is busy 0
log_has "== Port 7003: can't tell: other users' sockets are hidden from witr"
log_has "::warning title=setup-witr::Port 7003: can't tell whether it's in use"
summary_has "#### Port 7003: can't tell"

# Exit 2 for a socket no process on this system holds: in use all the same.
run 'a socket held from outside this system, with fail-on busy' 1 report.sh WITR_PORTS='7007 7008' WITR_LEFT_RUNNING=false WITR_FAIL_ON=busy
output_is busy 1
log_has '== Port 7007: free'
log_has '== Port 7008: in use, held from outside this system'

# Exit 2 for a port only a closed connection still holds: neither free nor
# in use.
run 'a port a closed connection still holds, with fail-on busy' 0 report.sh WITR_PORTS='7007 7009' WITR_LEFT_RUNNING=false WITR_FAIL_ON=busy
output_is busy 0
log_has '== Port 7007: free'
log_has '== Port 7009: not in use, but a closed connection still holds it'
log_has 'no process listening on port 7009; .* \(TIME_WAIT\)$'
log_lacks 'No matching process'
summary_has '#### Port 7009: not in use, but a closed connection still holds it'

# What can't be found out fails when fail-on needs it.
run "macOS hiding other users' sockets, with fail-on busy" 1 report.sh WITR_PORTS='7003 7007' WITR_LEFT_RUNNING=false WITR_FAIL_ON=busy
output_is busy 0
log_has "witr couldn't tell whether 1 of the ports checked is in use \(fail-on: busy\)"
run "a socket whose owner witr can't see, with fail-on warnings" 1 report.sh WITR_PORTS=7001 WITR_LEFT_RUNNING=false WITR_FAIL_ON=warnings
output_is warnings 0
log_has "witr couldn't tell whether it has warnings for 1 of the ports checked \(fail-on: warnings\)"

run 'ports witr exits 4 and 5 for, without fail-on' 0 report.sh WITR_PORTS='7004,7005' WITR_LEFT_RUNNING=false
output_is busy 0
log_has '::warning title=setup-witr::Port 7004 wasn.t checked: witr exited 4'
log_has '::warning title=setup-witr::Port 7005 wasn.t checked: witr exited 5'

run 'a port witr exits 5 for, with fail-on busy' 1 report.sh WITR_PORTS=7005 WITR_LEFT_RUNNING=false WITR_FAIL_ON=busy
log_has "witr couldn't tell whether 1 of the ports checked is in use \(fail-on: busy\)"

run 'a port with warnings, with fail-on warnings' 1 report.sh WITR_PORTS=7006 WITR_LEFT_RUNNING=false WITR_FAIL_ON=warnings
output_is busy 1
output_is warnings 1
log_has 'witr has warnings for 1 of the ports checked \(fail-on: warnings\)'

# A * isn't a file pattern: with files here, it would be their names.
touch "$work/a-file"
cd "$work" || exit 1
run 'a * in ports' 1 report.sh 'WITR_PORTS=*' WITR_LEFT_RUNNING=false
cd "$root" || exit 1
log_has "invalid port '\*' in ports"

# Too long for bash to compare as a number.
run 'a 20-digit port' 1 report.sh WITR_PORTS=99999999999999999999 WITR_LEFT_RUNNING=false
log_has "invalid port '99999999999999999999' in ports"
log_lacks 'integer expression'

run 'an invalid fail-on' 1 report.sh WITR_PORTS=7007 WITR_FAIL_ON=sometimes
log_has "invalid fail-on 'sometimes'"

# --- What the job left running ---

cat >"$work/witr/all.out" <<'EOF'
systemd (pid 1) → sleep (pid 4101)
systemd (pid 1) → python3 (pid 4102)
systemd (pid 1) → systemd (pid 900) → dbus-daemon (pid 901)
EOF
echo 'systemd (pid 1) → python3 (pid 4102)' >"$work/witr/listening.out"
printf '%s\n' 'Not read    : 1' '  pid 4200: permission denied' >"$work/witr/all.err"
printf '%s\n' 'Not read    : 1' '  pid 4200: permission denied' "Note        : 1 listening socket whose process witr can't see" >"$work/witr/listening.err"
echo 0 >"$work/witr/all.code"
echo 0 >"$work/witr/listening.code"

run 'leftovers, with fail-on left-running' 1 report.sh WITR_FAIL_ON=left-running
output_is left-running 2
output_is listening 1
log_has '2 processes are still running from this job \(fail-on: left-running\)'
log_has "Left out: the user's D-Bus session bus"
summary_has 'pid 4200: permission denied'
summary_has "1 listening socket whose process witr can't see"
calls_have "^all --short --user $(id -un) --since [0-9]+s$" "$work/witr/calls"

run 'user all and a since duration' 0 report.sh WITR_USER=all WITR_SINCE=45s
calls_have '^all --short --since 45s$' "$work/witr/calls"
calls_have '^all --short --listening --since 45s$' "$work/witr/calls"
calls_lack '--user' "$work/witr/calls"
log_has 'started by any user since 45s'

run 'another user' 0 report.sh WITR_USER=builder
calls_have '^all --short --user builder --since' "$work/witr/calls"

# A clock set back since setup-witr ran still gives witr a since it takes.
run 'a start time in the future' 0 report.sh SETUP_WITR_STARTED=$(($(date +%s) + 3600))
calls_have '^all --short --user .* --since 1s$' "$work/witr/calls"

# Windows: a service the service manager started for the user mid-job, with
# a helper under it, is left out; a job's task under an svchost.exe that was
# already running isn't.
cp "$work/witr/all.out" "$work/witr/all.keep"
cat >"$work/witr/all.out" <<'EOF'
? (parent pid 2384 exited) → bash.exe (pid 10060) → python.exe (pid 6936)
? (parent pid 2384 exited) → bash.exe (pid 10060)
wininit.exe (pid 864) → services.exe (pid 984) → svchost.exe (pid 9248)
wininit.exe (pid 864) → services.exe (pid 984) → svchost.exe (pid 9248) → backgroundTaskHost.exe (pid 9301)
wininit.exe (pid 864) → services.exe (pid 984) → svchost.exe (pid 1500) → mytask.exe (pid 9400)
EOF
run "Windows' own services" 1 report.sh WITR_FAIL_ON=left-running
output_is left-running 3
log_has 'Left out: 1 process Windows started for itself'
log_has 'mytask\.exe \(pid 9400\)'
log_lacks 'svchost\.exe \(pid 9248\)'
log_lacks 'backgroundTaskHost'

# A since from before the runner's own processes started lists them, pid 1
# included. Only the step's own processes take what runs under them along:
# what earlier steps left running ends up under pid 1.
echo 'tini (pid 1) → Runner.Listener (pid 7) → Runner.Worker (pid 8) → bash (pid 9) → bash (pid SELF)' >"$work/witr/pid-chain"
cat >"$work/witr/all.out" <<'EOF'
tini (pid 1)
tini (pid 1) → Runner.Listener (pid 7)
tini (pid 1) → Runner.Listener (pid 7) → Runner.Worker (pid 8)
tini (pid 1) → Runner.Listener (pid 7) → Runner.Worker (pid 8) → bash (pid 9)
tini (pid 1) → Runner.Listener (pid 7) → Runner.Worker (pid 8) → bash (pid 9) → cat (pid 10)
tini (pid 1) → sleep (pid 40)
tini (pid 1) → python3 (pid 41)
EOF
run "the runner's own processes, with a since before they started" 1 report.sh WITR_SINCE=30m WITR_FAIL_ON=left-running
output_is left-running 2
log_has 'sleep \(pid 40\)'
log_has 'python3 \(pid 41\)'
log_lacks 'Runner\.|cat \(pid 10\)|^tini \(pid 1\)$'
# Without a Runner.Worker above the step, such as outside a runner, pid 1
# is still only left out itself.
echo 'tini (pid 1) → bash (pid SELF)' >"$work/witr/pid-chain"
printf '%s\n' 'tini (pid 1)' 'tini (pid 1) → sleep (pid 40)' >"$work/witr/all.out"
run 'pid 1 above the step, with no runner' 1 report.sh WITR_SINCE=30m WITR_FAIL_ON=left-running
output_is left-running 1
log_has 'sleep \(pid 40\)'
rm "$work/witr/pid-chain"
mv "$work/witr/all.keep" "$work/witr/all.out"

# A since witr can't read is an invalid input, whatever fail-on is.
cp "$work/witr/all.err" "$work/witr/all.err.keep"
echo 4 >"$work/witr/all.code"
echo 'Error: invalid --since "yesterday": use a duration (90m, 1h, 2d) or a time (2026-11-29 10:00)' >"$work/witr/all.err"
run 'an invalid since' 1 report.sh WITR_SINCE=yesterday
log_has "witr all refused the report's inputs: invalid --since \"yesterday\""
echo 0 >"$work/witr/all.code"
mv "$work/witr/all.err.keep" "$work/witr/all.err"

echo 5 >"$work/witr/all.code"
echo 'Error: internal error' >"$work/witr/all.err"
run 'witr all failing, without fail-on' 0 report.sh
output_is left-running ''
log_has "::warning title=setup-witr::Can't list what the job left running: witr all exited 5"

run 'witr all failing, with fail-on listening' 1 report.sh WITR_FAIL_ON=listening
log_has "couldn't tell what the job left listening on a port \(fail-on: listening\)"
echo 0 >"$work/witr/all.code"
: >"$work/witr/all.err"

echo 5 >"$work/witr/listening.code"
run 'only the listening run failing, with fail-on left-running' 1 report.sh WITR_FAIL_ON=left-running
output_is left-running 2
output_is listening ''
log_has "Can't tell which of them are listening on a port"
echo 0 >"$work/witr/listening.code"

run 'no start time, without fail-on' 0 report.sh SETUP_WITR_STARTED=
log_has "::warning title=setup-witr::Can't list what the job left running without a start time"

run 'no start time, with fail-on left-running' 1 report.sh SETUP_WITR_STARTED= WITR_FAIL_ON=left-running
log_has "couldn't tell what the job left running \(fail-on: left-running\)"

echo 'witr v0.3.4 (commit stub, built today)' >"$work/witr/version"
run 'witr before 0.4.0, without fail-on' 0 report.sh
log_has "witr 0.3.4 can't list what the job left running"
run 'witr before 0.4.0, with fail-on left-running' 1 report.sh WITR_FAIL_ON=left-running
log_has 'need witr 0.4.0 or later'
echo 'witr v0.4.0 (commit stub, built today)' >"$work/witr/version"

# --- Attestations ---

file=$work/download
echo 'a download' >"$file"
attestations() {
  printf '%s\n' "$@" >"$work/web/attestations"
}
attestations 404 404 200
iso $(($(now) - 30)) >"$work/web/published_at"
run 'an attested release whose signing finishes while it waits' 0 attest.sh \
  SETUP_WITR_SIGNING_POLL=1 -- --expected --tag v9.9.9 --ref refs/tags/v9.9.9 --workflow .github/workflows/release.yml \
  "$file" owner/repo 'the download'
log_has 'may still be being signed. Looking again in 1 seconds'
log_has "Attestation OK: the download was built by owner/repo's release.yml workflow for v9.9.9"
calls_have '^attestation verify .* --repo owner/repo --signer-workflow owner/repo/.github/workflows/release.yml --source-ref refs/tags/v9.9.9$' "$work/web/gh-calls"

attestations 404
iso $(($(now) - 7200)) >"$work/web/published_at"
run 'an attested release, two hours old, with no attestations for the file' 1 attest.sh \
  -- --expected --tag v9.9.9 "$file" owner/repo 'the download'
log_has 'has no build attestations, but its release should have them'
log_lacks 'Looking again'

# Stand-ins for the clock: the first sleep returns at once, and from then on
# it's an hour later. With real seconds, a slow runner could use the window up
# before the first look.
mkdir -p "$work/clockbin"
printf '#!/usr/bin/env bash\nreal=%q\n' "$(command -v date)" >"$work/clockbin/date"
cat >>"$work/clockbin/date" <<'EOF'
if [ "$*" = +%s ] && [ -f "$STUB_WEB/slept" ]; then
  echo $(($("$real" +%s) + 3600))
else
  exec "$real" "$@"
fi
EOF
cat >"$work/clockbin/sleep" <<'EOF'
#!/usr/bin/env bash
echo "$1" >>"$STUB_WEB/slept"
EOF
chmod +x "$work/clockbin/date" "$work/clockbin/sleep"
iso $(($(now) - 2)) >"$work/web/published_at"
run 'an attested release still unsigned when the wait runs out' 1 attest.sh "PATH=$work/clockbin:$work/bin:$PATH" \
  SETUP_WITR_SIGNING_WINDOW=600 SETUP_WITR_SIGNING_POLL=20 -- --expected --tag v9.9.9 "$file" owner/repo 'the download'
log_has 'Looking again in 20 seconds'
log_has 'has no build attestations, but its release should have them'
[ "$(cat "$work/web/slept" 2>/dev/null)" = 20 ] || bad "it didn't wait 20 seconds once: $(tr '\n' ' ' <"$work/web/slept")"

run 'an older release without attestations, auto' 0 attest.sh -- "$file" owner/repo 'the download'
log_has 'checked against SHA256SUMS only'
run 'an older release without attestations, required' 1 attest.sh WITR_ATTESTATION=required -- "$file" owner/repo 'the download'
log_has 'has no build attestations'

attestations 200
echo 1 >"$work/web/gh-verify-code"
run 'gh refusing the attestation' 1 attest.sh -- --workflow .github/workflows/release.yml --ref refs/tags/v9.9.9 \
  "$file" owner/repo 'the download'
log_has "failed its build attestation check: gh couldn't confirm that owner/repo's release.yml workflow built it for v9.9.9"
log_lacks "doesn't match"
rm "$work/web/gh-verify-code"

echo '--repo --owner' >"$work/web/gh-verify-help"
run 'a gh too old to pin the workflow, auto' 0 attest.sh -- --workflow .github/workflows/release.yml "$file" owner/repo 'the download'
log_has '::notice title=setup-witr::.*too old to check which workflow made them'
run 'a gh too old to pin the workflow, required' 1 attest.sh WITR_ATTESTATION=required -- --workflow .github/workflows/release.yml \
  "$file" owner/repo 'the download'
# Help longer than a pipe holds, with the flag near the top: a reader that
# stopped at the first match would cut gh off mid-write, and pipefail would
# count that as gh failing.
awk 'BEGIN { print "--signer-workflow --source-ref"; for (i = 0; i < 40000; i++) print "a long help text, past what a pipe holds" }' \
  >"$work/web/gh-verify-help"
run 'a gh with long help' 0 attest.sh -- --workflow .github/workflows/release.yml --ref refs/tags/v9.9.9 \
  "$file" owner/repo 'the download'
log_has 'Attestation OK'
log_lacks 'too old'
rm "$work/web/gh-verify-help"

attestations 500
run "GitHub's API failing for an attested release, auto" 0 attest.sh -- --expected --tag v9.9.9 "$file" owner/repo 'the download'
log_has "::notice title=setup-witr::couldn't look up the build attestations for the download \(HTTP 500\)"

# --- Installing: which releases must be attested ---

release() {
  printf '#!/bin/sh\necho "witr v%s (commit stub, built today)"\n' "$1" >"$work/web/files/witr-linux-amd64"
  sum=$(sha256sum "$work/web/files/witr-linux-amd64" 2>/dev/null || shasum -a 256 "$work/web/files/witr-linux-amd64")
  echo "${sum%% *}  witr-linux-amd64" >"$work/web/files/SHA256SUMS"
}
release 0.4.0
attestations 404
iso $(($(now) - 7200)) >"$work/web/published_at"
run 'installing 0.4.0 with no attestations for the download, auto' 1 install.sh WITR_VERSION=0.4.0
log_has "witr v0.4.0's witr-linux-amd64 has no build attestations, but its release should have them"
[ ! -s "$work/path" ] || bad 'a refused download was still added to PATH'

attestations 200
run 'installing an attested 0.4.0' 0 install.sh WITR_VERSION=0.4.0
output_is version 0.4.0
calls_have '^attestation verify .* --repo pranshuparmar/witr --signer-workflow pranshuparmar/witr/.github/workflows/release.yml --source-ref refs/tags/v0.4.0$' "$work/web/gh-calls"
log_has "Attestation OK: witr v0.4.0's witr-linux-amd64 was built by pranshuparmar/witr's release.yml workflow for v0.4.0"

release 0.3.9
attestations 404
run 'installing 0.3.9, from before witr signed its releases' 0 install.sh WITR_VERSION=v0.3.9
output_is version 0.3.9
log_has 'has no build attestations; checked against SHA256SUMS only'

run 'a 32-bit runner' 1 install.sh WITR_VERSION=0.3.9 RUNNER_ARCH=ARM
log_has "unsupported runner architecture 'ARM': setup-witr runs on 64-bit runners \(X64 and ARM64\)"
[ ! -s "$work/path" ] || bad 'an unsupported runner still got witr on PATH'

# --- Installing on Windows: unpacking the zip ---

# Stand-ins for cygpath (paths unchanged, the system and Windows folders from
# STUB_SYSDIR and STUB_WINDIR), Windows' own tar and unzip. Both unpack the
# stub witr.exe, whatever the zip holds, and log how they were called.
mkdir -p "$work/winbin" "$work/sys" "$work/nosys"
cat >"$work/winbin/cygpath" <<'EOF'
#!/usr/bin/env bash
case $1 in
  -S) echo "$STUB_SYSDIR" ;;
  -W) echo "$STUB_WINDIR" ;;
  -u | -w) echo "$2" ;;
  *) exit 1 ;;
esac
EOF
cat >"$work/sys/tar.exe" <<'EOF'
#!/usr/bin/env bash
echo "tar $*" >>"$STUB_WEB/unpack-calls"
[ "$1" = -xf ] && [ "$3" = -C ] && [ -d "$4" ] || exit 1
cp "$STUB_WEB/witr.exe" "$4/$5"
EOF
cat >"$work/winbin/unzip" <<'EOF'
#!/usr/bin/env bash
echo "unzip $*" >>"$STUB_WEB/unpack-calls"
mkdir -p "$6" && cp "$STUB_WEB/witr.exe" "$6/$4"
EOF
chmod +x "$work/winbin/cygpath" "$work/sys/tar.exe" "$work/winbin/unzip"
echo 'not really a zip' >"$work/web/files/witr-windows-amd64.zip"
printf '#!/bin/sh\necho "witr v0.3.9 (commit stub, built today)"\n' >"$work/web/witr.exe"
sum=$(sha256sum "$work/web/files/witr-windows-amd64.zip" 2>/dev/null || shasum -a 256 "$work/web/files/witr-windows-amd64.zip")
echo "${sum%% *}  witr-windows-amd64.zip" >"$work/web/files/SHA256SUMS"
windows=(RUNNER_OS=Windows "PATH=$work/winbin:$work/bin:$PATH" WITR_VERSION=0.3.9)

: >"$work/web/unpack-calls"
run "installing on Windows, with Windows' own tar" 0 install.sh "${windows[@]}" STUB_SYSDIR="$work/sys"
output_is version 0.3.9
calls_have "^tar -xf .*/witr-windows-amd64\.zip -C .*/unpacked witr\.exe$" "$work/web/unpack-calls"
calls_lack '^unzip' "$work/web/unpack-calls"
[ -f "$work/cache/witr/0.3.9/x64/witr.exe" ] || bad "witr.exe isn't in the tool cache"

: >"$work/web/unpack-calls"
run "installing on Windows without Windows' own tar" 0 install.sh "${windows[@]}" STUB_SYSDIR="$work/nosys"
output_is version 0.3.9
calls_have '^unzip -q -o .*/witr-windows-amd64\.zip witr\.exe -d .*/unpacked$' "$work/web/unpack-calls"

# --- The report on Windows: what service hosts start ---

# Git Bash's ps -W, listing Windows processes with their programs; a start
# time can be one word or two.
cat >"$work/winbin/ps" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -W ] || exit 1
cat "$STUB_WITR/ps-W"
EOF
chmod +x "$work/winbin/ps"
cat >"$work/witr/ps-W" <<'EOF'
      PID    PPID    PGID     WINPID   TTY         UID    STIME COMMAND
  4201234       0       0       7444  ?         197108   Dec 14 C:\WINDOWS\system32\rundll32.exe
  4201240       0       0       9400  ?         197108 04:24:16 C:\hostedtoolcache\job tools\mytask.exe
EOF
# An svchost.exe that was already running starts rundll32.exe, from the
# Windows folder, with a helper under it, and the job's scheduled task, from
# elsewhere; taskhostw.exe has exited since witr listed it.
cat >"$work/witr/all.out" <<'EOF'
? (parent pid 2384 exited) → bash.exe (pid 10060) → python.exe (pid 6936)
? (parent pid 2384 exited) → bash.exe (pid 10060)
wininit.exe (pid 856) → services.exe (pid 948) → svchost.exe (pid 3776) → rundll32.exe (pid 7444)
wininit.exe (pid 856) → services.exe (pid 948) → svchost.exe (pid 3776) → rundll32.exe (pid 7444) → conhost.exe (pid 7450)
wininit.exe (pid 856) → services.exe (pid 948) → svchost.exe (pid 1500) → mytask.exe (pid 9400)
wininit.exe (pid 856) → services.exe (pid 948) → svchost.exe (pid 1500) → taskhostw.exe (pid 9500)
EOF
: >"$work/witr/all.err"
echo 0 >"$work/witr/all.code"
run "Windows programs that service hosts start" 1 report.sh RUNNER_OS=Windows "PATH=$work/winbin:$work/bin:$PATH" \
  STUB_WINDIR='C:\Windows' WITR_FAIL_ON=left-running
output_is left-running 3
log_has 'Left out: 1 process Windows started for itself'
log_has 'mytask\.exe \(pid 9400\)'
log_has 'programs from the Windows folder that those start'
log_lacks 'rundll32\.exe \(pid|conhost|taskhostw'

# --- The report on Windows: what Windows Explorer starts ---

# An explorer.exe that was already running starts apps set to start at login,
# one with a space in its name and a helper under it. An explorer.exe the job
# started counts, with what it runs, and so does what a program whose name
# only ends in explorer.exe starts.
cat >"$work/witr/all.out" <<'EOF'
? (parent pid 2944 exited) → bash.exe (pid 10228) → python.exe (pid 10140)
? (parent pid 2944 exited) → bash.exe (pid 10228)
explorer.exe (pid 768) → ServiceFabricLocalClusterManager.exe (pid 6248)
? (parent pid 700 exited) → Explorer.EXE (pid 768) → Tray App.exe (pid 6300)
? (parent pid 700 exited) → Explorer.EXE (pid 768) → Tray App.exe (pid 6300) → helper.exe (pid 6310)
? (parent pid 2944 exited) → explorer.exe (pid 9600)
? (parent pid 2944 exited) → explorer.exe (pid 9600) → viewer.exe (pid 9610)
myexplorer.exe (pid 50) → worker.exe (pid 9700)
EOF
explorer=(RUNNER_OS=Windows "PATH=$work/winbin:$work/bin:$PATH" 'STUB_WINDIR=C:\Windows' WITR_FAIL_ON=left-running)
run 'programs Windows Explorer starts' 1 report.sh "${explorer[@]}"
output_is left-running 5
log_has 'Left out: 2 processes Windows Explorer started'
log_has 'explorer\.exe \(pid 9600\) → viewer\.exe \(pid 9610\)'
log_has 'worker\.exe \(pid 9700\)'
log_lacks 'ServiceFabric|Tray App|helper\.exe'

# A runner started from the desktop is under explorer.exe itself. With a
# since from before it started, its own processes are listed and left out,
# but what the job left running under them still counts.
echo 'explorer.exe (pid 768) → cmd.exe (pid 20) → Runner.Listener.exe (pid 21) → Runner.Worker.exe (pid 22) → bash.exe (pid SELF)' >"$work/witr/pid-chain"
cat >"$work/witr/all.out" <<'EOF'
explorer.exe (pid 768) → cmd.exe (pid 20)
explorer.exe (pid 768) → cmd.exe (pid 20) → Runner.Listener.exe (pid 21)
explorer.exe (pid 768) → cmd.exe (pid 20) → Runner.Listener.exe (pid 21) → Runner.Worker.exe (pid 22)
explorer.exe (pid 768) → cmd.exe (pid 20) → Runner.Listener.exe (pid 21) → Runner.Worker.exe (pid 22) → node.exe (pid 40)
explorer.exe (pid 768) → ServiceFabricLocalClusterManager.exe (pid 6248)
EOF
run 'a runner started from the Windows desktop' 1 report.sh "${explorer[@]}" WITR_SINCE=30m
output_is left-running 1
log_has 'Left out: 1 process Windows Explorer started'
log_has 'node\.exe \(pid 40\)'
log_lacks 'ServiceFabric|Runner\.Worker\.exe \(pid 22\)$'
rm "$work/witr/pid-chain"

echo
if [ "$failures" -gt 0 ]; then
  echo "$failures checks failed"
  exit 1
fi
echo "All checks passed"
