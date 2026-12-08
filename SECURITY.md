# Security Policy

## Supported Versions

Security fixes go into a new release of setup-witr, and `@v1` moves to it.

| Version | Supported |
| ------- | --------- |
| 1.1.x (`@v1`) | :white_check_mark: |
| < 1.1   | :x: |

on these runners, GitHub-hosted or self-hosted:

| Runner OS | Supported |
| ------- | --------- |
| Linux   | :white_check_mark: |
| macOS   | :white_check_mark: |
| Windows | :white_check_mark: |

See [Runners](README.md#runners) for what a self-hosted runner needs.

## Reporting a Vulnerability

If you believe you have found a security vulnerability in setup-witr, please report it privately.

**How to report:**

Use the "Report a vulnerability" button in the repository's [Security](https://github.com/pranshuparmar/setup-witr/security) tab on GitHub. Only maintainers and the reporter will see the submission. Please don't open a public issue.

**What to report here:**

- A way to make setup-witr install a binary other than the one witr's release workflow built for the chosen release, past the `SHA256SUMS` or attestation check.
- The `token` input reaching a host other than github.com, or showing in a log.
- An input that runs a command, or changes what setup-witr runs.
- The report action putting more in the job summary than the README says it does.

A vulnerability in witr itself belongs in [witr's Security tab](https://github.com/pranshuparmar/witr/security).

These limits are by design, and the README describes them:

- `attestation: skip`, releases before 0.4.0 being checked against `SHA256SUMS` only, and `attestation: auto` going on with a notice when it can't run the check, such as without the GitHub CLI ([Checksums and attestations](README.md#checksums-and-attestations)).
- Command lines in the report's port explanations, which can hold secrets passed as arguments ([Secrets](README.md#secrets)).

**What to include in your report:**

- A description of the vulnerability.
- Steps to reproduce the issue, such as a workflow that shows it.
- Potential impact of the vulnerability.
- Any suggested mitigations or fixes.

## Our Response Process

1. **Acknowledgment**: We will acknowledge receipt of your report as soon as we can.
2. **Investigation**: We will investigate the report and determine the severity and impact.
3. **Fix**: If a vulnerability is confirmed, we will work on a fix, release a new version and move `@v1` to it as soon as possible.
4. **Disclosure**: We will coordinate the disclosure of the vulnerability with you to ensure that users have time to update.

## What setup-witr runs

The setup action downloads witr only from witr's GitHub releases, checks it against the release's `SHA256SUMS` and, from witr 0.4.0 on, its build attestations, and adds it to `PATH`. It runs witr only as `witr --version`, to check that the binary runs. The report action runs witr to read what holds ports and what the job left running, and never stops anything. Neither runs witr with `sudo`.

The `token` input is sent only to github.com: to its API, and to the GitHub CLI for the attestation check. It goes to `curl` through standard input, so it doesn't show in the process list. In workflows on other GitHub hosts, such as GitHub Enterprise Server, it isn't sent at all.

To pin this action exactly, use a commit SHA instead of `@v1`.
