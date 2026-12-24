#!/usr/bin/env bash
# Reports, in the job summary and the log, what holds the ports asked about
# and what the job started that is still running, then fails the step on
# whatever fail-on names. It only reads: it never stops anything, and never
# runs witr with sudo. Apart from bad inputs and a missing witr, it fails only
# on what fail-on names; what it can't find out is a warning, and a failure
# only when fail-on needs it.
#
# Inputs come from the environment:
#   WITR_PORTS         ports to explain, separated by spaces or commas
#   WITR_LEFT_RUNNING  true (the default) or false: list what the job left running
#   WITR_USER          whose processes count: the runner's user when empty, a name, or all
#   WITR_SINCE         when the job's processes start from: a duration or a local
#                      time; when empty, the time setup-witr recorded
#   WITR_FAIL_ON       left-running, listening, busy, warnings, separated by spaces or commas
set -euo pipefail
# No file name expansion: the inputs are split into words, and a * in them
# isn't a file pattern.
set -f
# shellcheck source=scripts/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[ -n "${GITHUB_OUTPUT:-}" ] || fail "GITHUB_OUTPUT isn't set: run this as a step of a GitHub Actions workflow"
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
command -v witr >/dev/null 2>&1 || fail "witr isn't on PATH: add pranshuparmar/setup-witr to the job before the report"

words() {
  printf '%s' "$1" | tr ',' ' '
}

fail_on=' '
for c in $(words "${WITR_FAIL_ON:-}"); do
  c=$(lower "$c")
  case $c in
    left-running | listening | busy | warnings) fail_on="$fail_on$c " ;;
    *) fail "invalid fail-on '$c': use left-running, listening, busy or warnings" ;;
  esac
done
wants() {
  case $fail_on in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

ports=''
for p in $(words "${WITR_PORTS:-}"); do
  # At most 5 digits first: bash can't compare longer numbers.
  if ! [[ $p =~ ^[0-9]{1,5}$ ]] || [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
    fail "invalid port '$p' in ports"
  fi
  ports="$ports $p"
done
if { wants busy || wants warnings; } && [ -z "$ports" ]; then
  fail "fail-on busy and warnings need ports to check"
fi

case $(lower "${WITR_LEFT_RUNNING:-true}") in
  true) list_left=1 ;;
  false) list_left=0 ;;
  *) fail "invalid left-running '${WITR_LEFT_RUNNING:-}': use true or false" ;;
esac
if wants left-running || wants listening; then
  list_left=1
fi

version=$(witr --version 2>/dev/null | tr -d '\r' | awk 'NR == 1 { sub(/^v/, "", $2); print $2 }')
major=${version%%.*}
minor=${version#*.}
minor=${minor%%.*}
has_all=0
if [[ $major =~ ^[0-9]+$ ]] && [[ $minor =~ ^[0-9]+$ ]] && { [ "$major" -gt 0 ] || [ "$minor" -ge 4 ]; }; then
  has_all=1
fi

# The summary is Markdown; witr's output goes in fences long enough that a
# command line can't close them.
md() {
  printf '%s\n' "$@" >>"$summary"
}
block() {
  md '````' "$1" '````' ''
}

last_pid() {
  awk '{ s = $0; p = ""; while (match(s, /\(pid [0-9]+\)/)) { p = substr(s, RSTART + 5, RLENGTH - 6); s = substr(s, RSTART + RLENGTH) } if (p != "") print p }'
}
count() {
  printf '%s\n' "$1" | grep -c . || true
}
# The PIDs of D-Bus session buses a user's systemd started (dbus-daemon, or
# dbus-broker-launch for dbus-broker): a systemd other than pid 1 directly
# above them.
session_buses() {
  awk '{ s = $0
    while (match(s, /systemd \(pid [0-9]+\) → dbus-(daemon|broker-launch) \(pid [0-9]+\)/)) {
      m = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
      match(m, /\(pid [0-9]+\)/); manager = substr(m, RSTART + 5, RLENGTH - 6)
      m = substr(m, RSTART + RLENGTH); match(m, /\(pid [0-9]+\)/)
      if (manager != 1) print substr(m, RSTART + 5, RLENGTH - 6)
    } }' | sort -u
}
# The PIDs of listed svchost.exe processes that Windows' service manager
# (services.exe) started directly: services Windows runs for the user.
# Only ones listed themselves: a job's process under an svchost.exe that was
# already running, such as a scheduled task, still counts.
windows_services() {
  awk '{ s = tolower($0)
    if (match(s, /services\.exe \(pid [0-9]+\) → svchost\.exe \(pid [0-9]+\)[[:space:]]*$/)) {
      m = substr(s, RSTART, RLENGTH); sub(/.*svchost\.exe \(pid /, "", m); sub(/\).*/, "", m); print m
    } }' | sort -u
}
# The PIDs of processes started directly by an svchost.exe that the service
# manager started, whenever that svchost.exe started.
service_children() {
  awk '{ s = tolower($0)
    if (match(s, /services\.exe \(pid [0-9]+\) → svchost\.exe \(pid [0-9]+\) → [^ ]+ \(pid [0-9]+\)[[:space:]]*$/)) {
      m = substr(s, RSTART, RLENGTH); sub(/.*\(pid /, "", m); sub(/\).*/, "", m); print m
    } }' | sort -u
}
# "<explorer's PID> <PID>" for each process Windows Explorer (explorer.exe)
# started directly. Program names can have spaces in them.
explorer_children() {
  awk '{ n = split($0, link, " → ")
    if (n > 1 && tolower(link[n - 1]) ~ /^explorer\.exe \(pid [0-9]+\)$/ && match(link[n], /\(pid [0-9]+\)[[:space:]]*$/)) {
      parent = link[n - 1]; sub(/.*\(pid /, "", parent); sub(/\).*/, "", parent)
      child = substr(link[n], RSTART + 5); sub(/\).*/, "", child)
      print parent, child
    } }' | sort -u
}
# windows_program <pid>: the program a Windows process runs, such as
# C:\Windows\System32\rundll32.exe, from Git Bash's list of Windows
# processes; nothing once it has exited.
windows_program() {
  ps -W 2>/dev/null | tr -d '\r' | awk -v p="$1" '$4 == p { if (match($0, /[A-Za-z]:\\/)) print substr($0, RSTART); exit }'
}
# The PIDs of processes whose chain is just launchd (pid 1) and themselves.
launchd_children() {
  awk '{ s = $0; n = 0
    while (match(s, /\(pid [0-9]+\)/)) { p = substr(s, RSTART + 5, RLENGTH - 6); if (n == 0) first = p; n++; s = substr(s, RSTART + RLENGTH) }
    if (n == 2 && first == 1) print p }'
}

# This script and the processes above it, as witr sees them, one per line:
# "<pid> step" for this step's own processes, the shells the runner started
# for it and this script, and "<pid> runner" for the runner's processes above
# them (Runner.Worker and up, or pid 1 outside a runner). What earlier steps
# left running can end up under those, such as orphans under pid 1.
own_pids() {
  local p=$$ top=$$
  if [ "${RUNNER_OS:-}" = Windows ] && [ -r "/proc/$$/winpid" ]; then
    # Windows sees each Git Bash process start from a short-lived copy of
    # its parent, so Git Bash's own records link the shells; witr's chain
    # takes over above the first of them.
    while [ "$p" != 1 ] && [ -r "/proc/$p/winpid" ]; do
      top=$(cat "/proc/$p/winpid")
      echo "$top step"
      p=$(cat "/proc/$p/ppid" 2>/dev/null) || break
    done
  fi
  witr --pid "$top" --short 2>/dev/null | tr -d '\r' | awk '{
    n = 0; worker = 0; s = $0
    while (match(s, /[^ ]+ \(pid [0-9]+\)/)) {
      m = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
      match(m, /\(pid [0-9]+\)/); pid[++n] = substr(m, RSTART + 5, RLENGTH - 6)
      if (tolower(m) ~ /^runner\.worker(\.exe)? /) worker = n
    }
    for (i = 1; i <= n; i++) print pid[i], ((i <= worker || pid[i] == "1") ? "runner" : "step")
  }' || true
}
verb() {
  if [ "$1" = 1 ]; then echo is; else echo are; fi
}
# processes <n> [is]: "1 process is" or "3 processes are".
processes() {
  local s=es
  [ "$1" = 1 ] && s=''
  printf '%s process%s' "$1" "$s"
  [ -z "${2:-}" ] || printf ' %s' "$(verb "$1")"
}

# Says, in the log, the summary and an annotation, what couldn't be found out.
warn() {
  annotate warning "$1"
  md "$1" ""
}

md "## witr report" ""

busy='' warnings=''
# Ports witr couldn't tell about: whether they're in use, and whether it has
# warnings for them (it can't when what holds the port is hidden from it).
untold_busy=0 untold_warnings=0
if [ -n "$ports" ]; then
  busy=0 warnings=0
  md "### Ports" ""
  for p in $ports; do
    set +e
    out=$(witr --port "$p" 2>&1 | tr -d '\r')
    code=$?
    set -e
    problem=''
    case $code in
      0) state='in use' busy=$((busy + 1)) ;;
      1 | 6) state='in use, with warnings' busy=$((busy + 1)) warnings=$((warnings + 1)) ;;
      2)
        # witr exits 2 as well for a socket no process on this system holds,
        # when nothing is hidden from it (as root, on Windows, and on macOS
        # unless macOS hides other users' sockets): something outside holds
        # it, such as a process in another PID namespace, or the kernel.
        if grep -qiE 'socket (was )?found' <<<"$out"; then
          state='in use, held from outside this system' busy=$((busy + 1))
          untold_warnings=$((untold_warnings + 1))
        else
          out=${out%%$'\n'*}
          # From 0.5.0, witr says when a closed connection still holds the
          # port (such as in TIME_WAIT). No process uses it, so it isn't
          # counted as in use, but until the connection is over a server may
          # fail to bind it.
          case $out in
            *"closed connection still holds it"*) state='not in use, but a closed connection still holds it' ;;
            *) state='free' ;;
          esac
        fi
        ;;
      3)
        # witr exits 3 when it finds a socket on the port but can't see whose
        # it is, and also, on macOS, when other users' sockets are hidden from
        # it and none of the user's own processes uses the port. Then it can't
        # tell whether the port is free.
        if grep -qiE 'socket (was )?found' <<<"$out"; then
          state='in use by a process hidden from this user' busy=$((busy + 1))
          untold_warnings=$((untold_warnings + 1))
        else
          case $out in
            *"sockets are hidden"*) why="other users' sockets are hidden from witr" ;;
            *) why="witr exited 3: what holds it is hidden from this user" ;;
          esac
          state="can't tell: $why"
          untold_busy=$((untold_busy + 1)) untold_warnings=$((untold_warnings + 1))
          problem="Port $p: can't tell whether it's in use: $why. Running witr with sudo can check."
        fi
        ;;
      *)
        state="not checked: witr exited $code"
        untold_busy=$((untold_busy + 1)) untold_warnings=$((untold_warnings + 1))
        problem="Port $p wasn't checked: witr exited $code"
        ;;
    esac
    echo "== Port $p: $state"
    printf '%s\n' "$out"
    [ -z "$problem" ] || annotate warning "$problem"
    md "#### Port $p: $state" ""
    block "$out"
  done
fi

left='' listening=''
if [ "$list_left" = 1 ]; then
  md "### Left running" ""
  if [ "$has_all" = 0 ]; then
    if wants left-running || wants listening; then
      fail "fail-on left-running and listening need witr 0.4.0 or later; this job has witr $version"
    fi
    note="witr $version can't list what the job left running: that needs witr 0.4.0 or later."
    echo "$note"
    md "$note" ""
  elif [ -z "${WITR_SINCE:-}" ] && [ -z "${SETUP_WITR_STARTED:-}" ]; then
    warn "Can't list what the job left running without a start time: add pranshuparmar/setup-witr earlier in the job, or set since."
  else
    from="since ${WITR_SINCE:-}"
    [ -n "${WITR_SINCE:-}" ] || from="since setup-witr ran"
    # A duration counts back from when witr starts, so it's worked out again
    # for each call: one listing can take seconds.
    since() {
      if [ -n "${WITR_SINCE:-}" ]; then
        printf '%s' "$WITR_SINCE"
      else
        # At least 1s, in case the clock was set back since setup-witr ran.
        local s=$(($(date +%s) - SETUP_WITR_STARTED + 1))
        [ "$s" -ge 1 ] || s=1
        printf '%ss' "$s"
      fi
    }
    who=${WITR_USER:-}
    if [ -z "$who" ] && [ "${RUNNER_OS:-}" = Windows ]; then
      # Git Bash names domain accounts DOMAIN+user; witr takes the bare name.
      who=${USERNAME:-$(id -un)}
      who=${who##*+}
    fi
    [ -n "$who" ] || who=$(id -un)
    set -- all --short
    if [ "$(lower "$who")" = all ]; then
      whose="any user"
    else
      set -- "$@" --user "$who"
      whose="$who"
    fi

    # witr writes to a file, not a pipe, so that nothing else this script
    # starts is running while it lists. Its notes, and the processes it
    # couldn't read, go to stderr.
    lst=$(mktemp "$(temp_dir)/witr-report.XXXXXX")
    errs=$(mktemp "$(temp_dir)/witr-report.XXXXXX")
    errs2=$(mktemp "$(temp_dir)/witr-report.XXXXXX")
    trap 'rm -f "$lst" "$errs" "$errs2"' EXIT
    set +e
    witr "$@" --since "$(since)" >"$lst" 2>"$errs"
    code=$?
    set -e
    if [ "$code" -eq 4 ]; then
      # Bad input: witr says which, such as a since it can't read.
      err=$(tr -d '\r' <"$errs" | sed -n 's/^Error: //p' | sed -n 1p)
      fail "witr all refused the report's inputs: ${err:-it exited 4}"
    elif [ "$code" -ne 0 ]; then
      tr -d '\r' <"$errs" >&2
      warn "Can't list what the job left running: witr all exited $code."
    else
      all=$(tr -d '\r' <"$lst")

      # This step's own shells are running too: this script's ancestors that
      # started in the window, and whatever runs under them. The runner's own
      # processes above the step can be listed too, when since reaches back
      # before they started; only their own lines go, since what earlier
      # steps left running can be under them.
      listed=" $(printf '%s\n' "$all" | last_pid | tr '\n' ' ') "
      skip=' ' runner=' '
      while read -r p kind; do
        [ -n "$p" ] || continue
        case $listed in
          *" $p "*)
            if [ "$kind" = step ]; then skip="$skip$p "; else runner="$runner$p "; fi
            ;;
        esac
      done <<<"$(own_pids)"
      # macOS starts its own background services as the runner's user while
      # a job runs, such as Spotlight's mdworker_shared indexing the files the
      # job writes. They're launchd's own children running a program that's
      # part of macOS; the job's orphans end up under launchd too, but run
      # their own. Many are short-lived: one that has exited since witr
      # listed it isn't left running either.
      system=0
      if [ "${RUNNER_OS:-}" = macOS ]; then
        for p in $(printf '%s\n' "$all" | launchd_children); do
          case $(ps -o comm= -p "$p" 2>/dev/null) in
            '') skip="$skip$p " ;;
            /System/* | /usr/libexec/*) skip="$skip$p " system=$((system + 1)) ;;
          esac
        done
      fi
      # On Linux the user's systemd starts the user's D-Bus session bus the
      # first time a program connects to it (development builds of witr did,
      # to ask that systemd about a process). It's part of the user's
      # session, not something the job left running.
      buses=0
      for p in $(printf '%s\n' "$all" | session_buses); do
        skip="$skip$p " buses=$((buses + 1))
      done
      # On Windows the service manager starts services as the runner's user
      # while a job runs, such as its per-user services, each in an
      # svchost.exe. No job starts svchost.exe itself; what runs under one
      # that's left out is Windows' too. Service hosts that were already
      # running start programs for the user as well, such as rundll32.exe:
      # those from the Windows folder are left out, but a job's own program,
      # such as a scheduled task's, isn't. One that has exited since witr
      # listed it isn't left running either.
      services=0
      for p in $(printf '%s\n' "$all" | windows_services); do
        skip="$skip$p " services=$((services + 1))
      done
      if [ "${RUNNER_OS:-}" = Windows ]; then
        windir=$(lower "$(cygpath -w "$(cygpath -W)" 2>/dev/null)")
        for p in $(printf '%s\n' "$all" | service_children); do
          prog=$(lower "$(windows_program "$p")")
          if [ -z "$prog" ]; then
            skip="$skip$p "
          elif [ -n "$windir" ] && [ "${prog#"$windir"\\}" != "$prog" ]; then
            skip="$skip$p " services=$((services + 1))
          fi
        done
      fi
      # Windows Explorer starts the apps set to start at login, which can
      # still be going on when a job begins (GitHub's Windows images have
      # Service Fabric's tray app), and what someone at a self-hosted runner
      # opens. None of it is the job's, unless the job started that
      # explorer.exe, which is then listed itself. A runner opened from the
      # desktop is under explorer.exe as well: its own processes are never
      # skipped here, since what the job left running can be under them.
      opened=0
      if [ "${RUNNER_OS:-}" = Windows ]; then
        while read -r parent p; do
          [ -n "$p" ] || continue
          case $listed in *" $parent "*) continue ;; esac
          case "$skip$runner" in *" $p "*) continue ;; esac
          skip="$skip$p " opened=$((opened + 1))
        done <<<"$(printf '%s\n' "$all" | explorer_children)"
      fi
      theirs() {
        awk -v skip="$skip" -v runner="$runner" '{
          s = $0; keep = 1; last = ""
          while (match(s, /\(pid [0-9]+\)/)) {
            last = substr(s, RSTART + 5, RLENGTH - 6)
            if (index(skip, " " last " ")) { keep = 0; break }
            s = substr(s, RSTART + RLENGTH)
          }
          if (keep && last != "" && index(runner, " " last " ")) keep = 0
          if (keep && $0 != "") print
        }'
      }

      left_list=$(printf '%s\n' "$all" | theirs)
      left=$(count "$left_list")
      set +e
      witr "$@" --listening --since "$(since)" >"$lst" 2>"$errs2"
      code=$?
      set -e
      if [ "$code" -eq 0 ]; then
        listening_list=$(tr -d '\r' <"$lst" | theirs)
        listening=$(count "$listening_list")
      fi

      echo "== Left running: $(processes "$left") started by $whose $from"
      [ "$left" -eq 0 ] || printf '%s\n' "$left_list"
      if [ "$left" -eq 0 ]; then
        md "Nothing started by $whose $from is still running." ""
      else
        md "$(processes "$left") started by $whose $from, still running:" ""
        block "$left_list"
      fi
      if [ -z "$listening" ]; then
        tr -d '\r' <"$errs2" >&2
        warn "Can't tell which of them are listening on a port: witr all --listening exited $code."
      elif [ "$listening" -gt 0 ]; then
        echo "== Of those, listening on a port: $listening"
        printf '%s\n' "$listening_list"
        md "Of those, $(processes "$listening" is) listening on a port:" ""
        block "$listening_list"
      fi
      if [ "$buses" -gt 0 ]; then
        note="Left out: the user's D-Bus session bus, which the user's systemd starts when a program first uses it."
        echo "== $note"
        md "$note" ""
      fi
      if [ "$system" -gt 0 ]; then
        note="Left out: $(processes "$system") macOS started for itself (programs under /System or /usr/libexec that launchd runs, such as Spotlight's indexers)."
        echo "== $note"
        md "$note" ""
      fi
      if [ "$services" -gt 0 ]; then
        note="Left out: $(processes "$services") Windows started for itself (services that Windows' service manager, services.exe, runs in svchost.exe for the user, and programs from the Windows folder that those start, such as rundll32.exe)."
        echo "== $note"
        md "$note" ""
      fi
      if [ "$opened" -gt 0 ]; then
        note="Left out: $(processes "$opened") Windows Explorer started (explorer.exe, already running before then: apps set to start at login, or opened from the desktop)."
        echo "== $note"
        md "$note" ""
      fi

      # witr's notes say when a list may be incomplete: processes it couldn't
      # read, or listeners it can't see. The listening run repeats the first
      # run's, so only its own notes are added.
      notes=$({
        tr -d '\r' <"$errs"
        [ -z "$listening" ] || tr -d '\r' <"$errs2" | grep '^Note' || true
      } | awk 'NF && !seen[$0]++')
      if [ -n "$notes" ]; then
        echo "== witr's notes on these lists"
        printf '%s\n' "$notes"
        n=$(count "$notes")
        md "witr's notes on these lists:" ""
        if [ "$n" -gt 20 ]; then
          block "$(printf '%s\n' "$notes" | sed -n 1,20p)"
          md "The first 20 of $n lines; the step's log has them all." ""
        else
          block "$notes"
        fi
      fi
    fi
  fi
fi

{
  echo "busy=$busy"
  echo "warnings=$warnings"
  echo "left-running=$left"
  echo "listening=$listening"
} >>"$GITHUB_OUTPUT"

failed=0
# check <fail-on> <count> <message>: fails on a count above 0 that fail-on names.
check() {
  if wants "$1" && [ "${2:-0}" -gt 0 ]; then
    annotate error "$3 (fail-on: $1)"
    failed=1
  fi
}
# unknown <fail-on> <message>: fails when fail-on names what couldn't be found out.
unknown() {
  if wants "$1"; then
    annotate error "$2 (fail-on: $1)"
    failed=1
  fi
}
check left-running "$left" "$(processes "${left:-0}" is) still running from this job"
check listening "$listening" "$(processes "${listening:-0}" is) still listening on a port from this job"
check busy "$busy" "$busy of the ports checked $(verb "${busy:-0}") in use"
check warnings "$warnings" "witr has warnings for $warnings of the ports checked"
if [ "$list_left" = 1 ]; then
  [ -n "$left" ] || unknown left-running "couldn't tell what the job left running"
  [ -n "$listening" ] || unknown listening "couldn't tell what the job left listening on a port"
fi
if [ "$untold_busy" -gt 0 ]; then
  unknown busy "witr couldn't tell whether $untold_busy of the ports checked $(verb "$untold_busy") in use"
fi
if [ "$untold_warnings" -gt 0 ]; then
  unknown warnings "witr couldn't tell whether it has warnings for $untold_warnings of the ports checked"
fi
exit "$failed"
