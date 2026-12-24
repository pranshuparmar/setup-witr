<div align="center">

# setup-witr

### witr for GitHub Actions
A GitHub Action that installs [witr](https://github.com/pranshuparmar/witr) ("Why Is This Running?") on Linux, macOS and Windows runners,<br>
so a job can ask what holds a port and what started a process,<br>
and a companion action that puts the answers in the job summary.

[![Marketplace](https://img.shields.io/github/v/release/pranshuparmar/setup-witr?label=Marketplace&style=flat-square)](https://github.com/marketplace/actions/setup-witr) [![Self-test](https://img.shields.io/github/actions/workflow/status/pranshuparmar/setup-witr/test.yml?branch=main&event=push&label=self-test&style=flat-square)](https://github.com/pranshuparmar/setup-witr/actions/workflows/test.yml) [![Runners](https://img.shields.io/badge/runners-linux%20%7C%20macos%20%7C%20windows-blue?style=flat-square)](#runners) [![FreeBSD in a VM](https://img.shields.io/badge/in%20vm-freebsd-blue?style=flat-square)](#use-witr-on-freebsd) [![witr stars](https://img.shields.io/github/stars/pranshuparmar/witr?label=witr%20stars&style=flat-square)](https://github.com/pranshuparmar/witr)

<table align="center">
<tr>
<td align="center"><b>🔌 Busy ports explained</b><br><code>witr --port 8080</code><br><sub><a href="#explain-address-already-in-use-when-tests-fail">"address already in use" →</a></sub></td>
<td align="center"><b>📋 Report in the job summary</b><br><code>ports: 5432 6379</code><br><sub><a href="#the-report-action">The report action →</a></sub></td>
<td align="center"><b>⚡ One line to install</b><br><code>uses: pranshuparmar/setup-witr@v1</code><br><sub><a href="#usage">Usage →</a></sub></td>
</tr>
</table>

<img width="2464" alt="setup-witr, why is this running? in your CI. A workflow with an nginx service container on port 8080: npm test fails with EADDRINUSE, address already in use, and the step witr --port 8080 || true names the nginx container that holds the port" src="https://github.com/user-attachments/assets/27d9498b-c47e-4352-bd7a-05d1b5d8998d" />

</div>

---

<div align="center">

[**What it looks like**](#what-it-looks-like) • [**Usage**](#usage) • [**Report action**](#the-report-action) • [**Recipes**](#recipes) • [**Notes**](#notes) • [**Versions**](#versions)

</div>

---

witr explains why a process is running: given a port, a process name, a PID, a file or a container, it names what started it and what keeps it running (a service, a container, a shell, cron, a process manager) and warns about anything unusual. In CI that answers questions like "what is already on port 5432?" or "what did this job leave behind?" in one command.

The setup action downloads the witr release you choose, checks it against the release's `SHA256SUMS` and, from witr 0.4.0 on, its build attestations, and adds it to `PATH`. It only installs: apart from `witr --version`, which checks that the binary runs, it doesn't run witr.

## What it looks like

When tests fail with `EADDRINUSE: address already in use`, witr says what holds the port. In this job an nginx service container publishes port 8080, and witr explains it without root:

```yaml
    services:
      web:
        image: nginx:alpine
        ports:
          - 8080:80
    steps:
      - uses: pranshuparmar/setup-witr@v1

      - run: npm test

      - name: Explain the port
        if: failure()
        run: witr --port 8080 || true
```

witr's answer, from a run on `ubuntu-latest`, shortened:

```
Target      : nginx

Process     : nginx (pid 2418) {forked}
Container   : docker: 3e7104a4444e49d0a121ce4ac273f048_nginxalpine_20b6db (id a1c82c1e7a9b)
Image       : nginx:alpine
Published   : 0.0.0.0:8080->80/tcp, [::]:8080->80/tcp

Source      : docker (container)
```

<details>
<summary>The whole answer</summary>

```
Target      : nginx

Process     : nginx (pid 2418) {forked}
User        : root
Security    : AppArmor docker-default (enforce)
Container   : docker: 3e7104a4444e49d0a121ce4ac273f048_nginxalpine_20b6db (id a1c82c1e7a9b)
Image       : nginx:alpine
Published   : 0.0.0.0:8080->80/tcp, [::]:8080->80/tcp
Command     : nginx: master process nginx -g daemon off;
Started     : just now (Sun 2026-12-06 04:52:55 +00:00)

Why It Exists :
  systemd (pid 1) → ? (original parent exited) → containerd-shim-runc-v2 (pid 2394) → nginx (pid 2418)

Source      : docker (container)
Logs        : docker logs 3e7104a4444e49d0a121ce4ac273f048_nginxalpine_20b6db

Warnings    :
  • Process is running as root
  • Container has no healthcheck configured
```

</details>

## Usage

```yaml
steps:
  - uses: pranshuparmar/setup-witr@v1
  - run: witr --version
```

To pin a release:

```yaml
  - uses: pranshuparmar/setup-witr@v1
    with:
      version: 0.5.0
```

Make it the job's first step if you'll use the [report](#the-report-action): the report counts what the job started from when setup-witr ran.

### Inputs

| Input | Default | Description |
|---|---|---|
| `version` | `latest` | The witr release to install: `0.5.0`, `v0.5.0` or `latest`. |
| `attestation` | `auto` | Whether to check the download against the release's [build attestations](#checksums-and-attestations). `auto` checks witr 0.4.0 and later, whose releases are signed, and fails when the check does; older releases are checked against `SHA256SUMS` only. `required` fails unless the check passes, older releases included. `skip` doesn't check. |
| `token` | `${{ github.token }}` | Used for the GitHub API: looking up the latest release and its attestations, which the API limits for anonymous calls. It's sent only to github.com, and only from workflows on github.com. |

### Outputs

| Output | Description |
|---|---|
| `version` | The installed version as witr reports it, without the `v` (such as `0.5.0`). |
| `path` | The folder that holds the `witr` binary. It's already on `PATH` for later steps. |

### Runners

| | x64 | ARM64 |
|---|---|---|
| Linux | ✓ | ✓ |
| macOS | ✓ | ✓ |
| Windows | ✓ | ✓ |

On self-hosted runners and in container jobs the machine needs `bash` and `curl`, plus `sha256sum` or `shasum`, and on Windows either Windows' own `tar.exe` (Windows 10, Windows Server 2019 and later have it) or `unzip`. Checking attestations also needs the GitHub CLI, which GitHub's hosted runners have. Nothing is cached between jobs: each run downloads the binary again.

GitHub has no FreeBSD runners. To use witr in a FreeBSD VM, see [Use witr on FreeBSD](#use-witr-on-freebsd).

## The report action

`pranshuparmar/setup-witr/report` puts what witr finds into the job summary, on the run's page, and can fail the job on it. Add it as the job's last step, after setup-witr:

```yaml
steps:
  - uses: pranshuparmar/setup-witr@v1

  # ... the job's own steps ...

  - uses: pranshuparmar/setup-witr/report@v1
    if: always()
    with:
      ports: 5432 6379
      fail-on: listening
```

The report jobs in this repository's [self-test runs](https://github.com/pranshuparmar/setup-witr/actions/workflows/test.yml) show real summaries. The summary has:

- **Ports:** witr's explanation of each port in `ports`: what holds it and what started that, or that it's free. With witr 0.5.0 or later it also says when only a closed connection still holds the port (such as in `TIME_WAIT`); that isn't counted as in use, but a server may fail to bind the port until the connection is over.
- **Left running:** every process the runner's user started since setup-witr ran that is still running, and which of them are listening on a port (witr 0.4.0 or later). The report leaves out its own step's processes. On macOS it also leaves out the background services macOS starts for itself while the job runs, such as Spotlight's indexers: programs under `/System` or `/usr/libexec` that launchd started. On Linux it leaves out the user's D-Bus session bus, which the user's systemd starts when a program first uses it. On Windows it leaves out what Windows starts for the user while the job runs: each `svchost.exe` that `services.exe` started, with what runs under it, and programs from the Windows folder, such as `rundll32.exe`, that any such `svchost.exe` starts. A job's own program started that way, such as a scheduled task's, still counts. It also leaves out what an `explorer.exe` that was already running starts, with what runs under it, such as apps set to start at login; that includes a program the job itself opens through Explorer. Use it on self-hosted runners, where whatever a job leaves running gets in the way of the next job.

It only reads: it never stops anything and never runs witr with sudo.

The step fails on invalid inputs, and otherwise only on what `fail-on` names. What the report can't find out, such as whether a port is in use or a list it couldn't make, is a warning on the run's page, and fails the step only when `fail-on` needs it. witr's notes on the lists, such as processes it couldn't read, are in the summary under them.

### Report inputs

| Input | Default | Description |
|---|---|---|
| `ports` | | Ports to explain, separated by spaces or commas. |
| `left-running` | `true` | Whether to list what the job left running. Needs witr 0.4.0 or later; with an older witr the report says so and goes on. |
| `user` | the runner's user | Whose processes count as the job's: a user name, or `all`. |
| `since` | when setup-witr ran | Where "left running" starts from: a duration (`90m`) or a local time (`2026-12-01 10:00`). |
| `fail-on` | | Fail the step when any of these hold, separated by spaces or commas. `left-running`: something the job started is still running. `listening`: something it started is still listening on a port. `busy`: a port in `ports` is in use, or witr can't tell whether it is. `warnings`: witr has warnings for a port in `ports`, or can't tell because what holds it is hidden from witr, such as a system service on Linux without sudo. Empty fails only on invalid inputs. |

### Report outputs

| Output | Description |
|---|---|
| `busy` | How many of the ports checked are in use. A port witr can't tell about isn't counted. Empty when no ports were given. |
| `warnings` | How many of the ports checked witr has warnings for. Empty when no ports were given. |
| `left-running` | How many processes the job started are still running. Empty when not checked. |
| `listening` | How many of those are listening on a port. Empty when not checked. |

## Recipes

These use bash, the default shell on Linux and macOS runners. On Windows add `shell: bash` to the step, or set it for the whole job with `defaults.run.shell: bash`.

### Explain "address already in use" when tests fail

When tests fail with "address already in use" (`EADDRINUSE`), ask witr who holds the port. The step runs only if an earlier one failed:

```yaml
  - uses: pranshuparmar/setup-witr@v1

  - run: npm test

  - name: Explain the database port
    if: failure()
    run: witr --port 5432 || true
```

`witr --port 5432 --port 6379` explains several ports at once. To have the answer on the run's page instead of in the step's log, write it to the job summary:

```yaml
  - name: Explain the database port
    if: failure()
    run: |
      {
        echo '### What holds port 5432'
        echo '```'
        witr --port 5432 2>&1 || true
        echo '```'
      } >> "$GITHUB_STEP_SUMMARY"
```

The [report](#the-report-action) does the same for every port in `ports`.

### Stop early when a port is already in use

On a self-hosted runner, a server left over from an earlier job can hold the port the tests need, so they fail with "address already in use", or Docker with "port is already allocated" when it publishes a container's port. Check at the start of the job, so it fails at once with witr's explanation of what holds the port, instead of partway through the tests:

```yaml
  - uses: pranshuparmar/setup-witr@v1

  - uses: pranshuparmar/setup-witr/report@v1
    with:
      ports: 5432
      left-running: false
      fail-on: busy
```

### List what the job left running

On self-hosted runners, which aren't thrown away after each job, servers and watchers a job starts can outlive it and get in the way of the next one. The [report](#the-report-action) lists them, and `fail-on: left-running` (or `listening`, for servers only) fails the job until they're cleaned up (witr 0.4.0 or later):

```yaml
  - uses: pranshuparmar/setup-witr@v1

  # ... the job's own steps ...

  - uses: pranshuparmar/setup-witr/report@v1
    if: always()
    with:
      fail-on: left-running
```

In a plain step, `witr all --user "$(id -un)" --since 30m --short` lists the same over the last 30 minutes, including the shell running that step.

### Keep a record of what ran

Save every process on the machine, with what started it, alongside the job's results (witr 0.4.0 or later):

```yaml
  - name: Snapshot the machine's processes
    if: always()
    run: witr all --json > witr-snapshot.json

  - uses: actions/upload-artifact@v7
    if: always()
    with:
      name: witr-snapshot
      path: witr-snapshot.json
```

The document's shape is described in [witr's JSON output](https://github.com/pranshuparmar/witr#83-json-output). Read the note on [secrets](#secrets) before uploading one.

### See every process on Linux

Without root, witr can't see what other users' processes have open, so for a port a root service holds it can only say whose it is, and exits 3. GitHub's Linux runners allow sudo without a password:

```yaml
  - run: sudo "$(command -v witr)" --port 80 || true
```

Give sudo the full path: sudo replaces `PATH` with a fixed list that doesn't include the folder witr was installed in, so `sudo witr` says "command not found". The same works on macOS runners. The recipes above take it too, for example `sudo "$(command -v witr)" all --json`.

### Use witr on FreeBSD

GitHub has no FreeBSD runners, so FreeBSD jobs run in a virtual machine on a Linux runner, for example with [vmactions/freebsd-vm](https://github.com/vmactions/freebsd-vm). Steps that use an action, setup-witr included, run on the Linux runner rather than in the VM, so install witr in the VM's script instead. witr's releases include FreeBSD binaries for x64 and ARM64, and `uname -m` picks the right one:

```yaml
  freebsd:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7

      - uses: vmactions/freebsd-vm@v1
        with:
          run: |
            set -e
            url=https://github.com/pranshuparmar/witr/releases/latest/download
            asset=witr-freebsd-$(uname -m)
            fetch -q -o /tmp/witr "$url/$asset"
            fetch -q -o /tmp/SHA256SUMS "$url/SHA256SUMS"
            want=$(awk -v a="$asset" '$2 == a { print $1 }' /tmp/SHA256SUMS)
            if [ -z "$want" ] || [ "$(sha256 -q /tmp/witr)" != "$want" ]; then
              echo "$asset doesn't match the release's SHA256SUMS" >&2
              exit 1
            fi
            install -m 755 /tmp/witr /usr/local/bin/witr

            # ... the job's own commands ...
            witr --port 5432 || true
```

To pin a release, change `releases/latest/download` to `releases/download/v0.5.0`. The script runs as root in the VM, so witr sees every process without sudo. The download is checked against `SHA256SUMS` only, not against [attestations](#checksums-and-attestations).

## Notes

### Exit codes

witr exits with a code that says what it found, and anything but 0 fails a step:

| Code | Meaning |
|---|---|
| 0 | Found, no warnings |
| 1 | Found, with warnings. Not a failure |
| 2 | Not found |
| 3 | Something is hidden from this user: try sudo |
| 4 | Bad input |
| 5 | Internal error |
| 6 | Found, but what started it can't be traced |

`witr all` exits 0 whenever it ran. When witr is there to explain rather than to judge, add `|| true` in bash, or `continue-on-error: true` to the step in any shell. In PowerShell, Windows' default shell, `|| true` doesn't work. Details are in [witr's exit codes](https://github.com/pranshuparmar/witr#81-exit-codes). The [report action](#the-report-action) fails only on invalid inputs and on what `fail-on` names.

### Secrets

- Never use `--env` in CI. It prints processes' environment variables, where tokens and passwords usually live.
- Command lines can hold secrets too, when a tool takes a token as an argument. GitHub masks registered secrets in the job's log, but not in uploaded artifacts, so a snapshot keeps them in full. The report's port explanations put command lines in the job summary, which anyone who can see the run can read. Pass secrets through environment variables or files rather than arguments, or don't snapshot or report ports in jobs that handle them.

### Container jobs

In a job that runs inside a container (`container:`), witr runs in that container and sees only its processes, not the runner's. The image needs `bash` and `curl`, and the GitHub CLI to check [attestations](#checksums-and-attestations) fully; without it the setup action says so in a notice.

### Service containers

A port published by a service container is held on the runner by Docker's `docker-proxy`, which runs as root. witr explains it as the container behind it, with or without sudo: the container's name, image, published ports and main process. Without root that takes the `docker` command, which the runner's user can use on GitHub's runners; sudo adds details such as the working directory. Most service images run as root and have no healthcheck. From 0.5.0 on, witr lists both as notes, which don't change its exit code. witr 0.4.0 and earlier warn about them, so there expect exit code 1, and expect `fail-on: warnings` to fail.

### macOS

GitHub's macOS runners run macOS 26 (`macos-latest`) and macOS 15 (`macos-15-intel`) as of December 2026. There witr sees other users' listeners without root; only details such as a root process's working directory need sudo.

On macOS 27 and later, macOS can hide other users' sockets from witr without root: it does for a copy of witr that was re-signed (ad hoc or with a self-signed certificate), and for witr started by a program that is only ad-hoc signed, such as a Homebrew tool or a Go program. There, a port that none of your own processes uses says "other users' sockets are hidden from witr" and exits 3, because witr can't tell whether another user's process holds it; run witr with sudo, as above, to see. The report shows such a port as "can't tell", with a warning, and doesn't count it as in use; `fail-on: busy` fails on it, since whether it's free can't be found out.

### Checksums and attestations

The download is checked against the `SHA256SUMS` file published with the same release, so a corrupt or altered download fails the step and nothing is installed. On its own that can't catch a release that was itself tampered with, since both come from the same place.

Build attestations close that gap: GitHub's signed record that a file was built by the witr repository's own release workflow. witr's releases are signed from 0.4.0 on, and for those the setup action checks the download with `gh attestation verify` before installing it, requiring that witr's release workflow (`.github/workflows/release.yml`) built it for that release's tag. A download that has no attestations, or that the check refuses, fails the step with `attestation: auto` too, and nothing is installed. gh also refuses when it can't reach GitHub or Sigstore to check, for example from a self-hosted runner behind a firewall; there, `attestation: skip` installs without the check. When the check can't run, `auto` goes on with a notice and `required` fails. That happens without the GitHub CLI, which most container jobs' images don't have: the download has still been looked up, and one with no attestations is refused, but gh hasn't checked who signed them. It also happens when GitHub's API doesn't answer the lookup, and then the download is checked against `SHA256SUMS` only.

Only build provenance counts. The release attestations GitHub adds to immutable releases only show that a file hasn't changed since it was published, not who built it. Releases before 0.4.0, including 0.3.4, have no build attestations and are checked against `SHA256SUMS` only; `attestation: required` refuses them.

From 0.5.0 on, witr's release workflow signs a release's files before it publishes the release, so one you can download already has its attestations. If a release that came out in the last 10 minutes has none all the same, the setup action looks again every 20 seconds until those 10 minutes are up, and then fails.

To pin this action itself exactly, use a commit SHA instead of `@v1`.

## Versions

`@v1` follows the latest 1.x release of this action, for both `setup-witr` and `setup-witr/report`. `@v1.1.0` or a commit SHA pins it. The action's version and witr's version are separate: `version:` chooses witr's.
