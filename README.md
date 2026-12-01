# setup-witr

A GitHub Action that installs [witr](https://github.com/pranshuparmar/witr) ("Why Is This Running?") on Linux, macOS and Windows runners.

witr explains why a process is running: given a port, a process name, a PID, a file or a container, it names what started it and what keeps it running (a service, a container, a shell, cron, a process manager) and warns about anything unusual. In CI that answers questions like "what is already on port 5432?" or "what did this job leave behind?" in one command.

The action downloads the witr release you choose, checks it against the release's `SHA256SUMS`, and adds it to `PATH`. It only installs: it never runs witr itself.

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
      version: 0.4.0
```

### Inputs

| Input | Default | Description |
|---|---|---|
| `version` | `latest` | The witr release to install: `0.4.0`, `v0.4.0` or `latest`. |
| `token` | `${{ github.token }}` | Used only to look up the latest release through the GitHub API, which limits anonymous calls. It's sent only to api.github.com, and only from workflows on github.com. |

### Outputs

| Output | Description |
|---|---|
| `version` | The installed version as witr reports it, without the `v` (such as `0.4.0`). |
| `path` | The folder that holds the `witr` binary. It's already on `PATH` for later steps. |

### Runners

| | x64 | ARM64 |
|---|---|---|
| Linux | ✓ | ✓ |
| macOS | ✓ | ✓ |
| Windows | ✓ | ✓ |

On self-hosted runners and in container jobs the machine needs `bash` and `curl`, plus `sha256sum` or `shasum` (and `unzip` on Windows, which Git for Windows includes). Nothing is cached between jobs: each run downloads the binary again, under 10 MB.

## Recipes

These use bash, the default shell on Linux and macOS runners. On Windows add `shell: bash` to the step, or set it for the whole job with `defaults.run.shell: bash`.

### Explain a busy port when a step fails

When tests fail with "address already in use", ask witr who holds the port. The step runs only if an earlier one failed:

```yaml
  - uses: pranshuparmar/setup-witr@v1

  - run: npm test

  - name: Explain the database port
    if: failure()
    run: witr --port 5432 || true
```

`witr --port 5432 --port 6379` explains several ports at once.

### List what the job left running

On self-hosted runners, which aren't thrown away after each job, servers and watchers a job starts can outlive it and get in the way of the next one. Record when the job starts, then list what the runner's user started since and is still running (witr 0.4.0 or later):

```yaml
  - name: Record the job's start
    run: echo "JOB_START=$(date '+%Y-%m-%d %H:%M:%S')" >> "$GITHUB_ENV"

  - uses: pranshuparmar/setup-witr@v1

  # ... the job's own steps ...

  - name: List what the job left running
    if: always()
    run: witr all --user "$(id -un)" --since "$JOB_START" --short
```

The list includes the shell running that last step. `--summary` instead of `--short` groups the processes by what keeps them running.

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

`witr all` exits 0 whenever it ran. When witr is there to explain rather than to judge, add `|| true` in bash, or `continue-on-error: true` to the step in any shell. In PowerShell, Windows' default shell, `|| true` doesn't work. Details are in [witr's exit codes](https://github.com/pranshuparmar/witr#81-exit-codes).

### Secrets

- Never use `--env` in CI. It prints processes' environment variables, where tokens and passwords usually live.
- Command lines can hold secrets too, when a tool takes a token as an argument. GitHub masks registered secrets in the job's log, but not in uploaded artifacts, so a snapshot keeps them in full. Pass secrets through environment variables or files rather than arguments, or don't upload a snapshot from jobs that handle them.

### Container jobs

In a job that runs inside a container (`container:`), witr runs in that container and sees only its processes, not the runner's. The image needs `bash` and `curl`.

### Service containers

A port published by a service container is held on the runner by Docker's `docker-proxy`, which runs as root; witr explains it as the container behind it. With `sudo` it can also show the container's own processes. Without root, witr 0.4.0 and later still name the container, through the `docker` command, which the runner's user can use on GitHub's runners.

### macOS

On macOS 27 and later, the system hides every other user's sockets from witr unless it runs as root. There, a port that none of your own processes uses says "other users' sockets are hidden from witr" and exits 3; run witr with sudo, as above, to see it.

### Checksums

The download is checked against the `SHA256SUMS` file published with the same release, so a corrupt or altered download fails the step and nothing is installed. Since both come from the same place, the check can't catch a release that was itself tampered with. To pin this action exactly, use a commit SHA instead of `@v1`.

## Versions

`@v1` follows the latest 1.x release of this action. `@v1.0.0` or a commit SHA pins it. The action's version and witr's version are separate: `version:` chooses witr's.

## License

[Apache-2.0](LICENSE), like witr.
