---
name: test-setup
description: Use after editing windows/, bootstrap.ps1, git/ or vscode/, or when you need to know whether setup works. Tests setup, restore and the Claude Code hooks without touching the real machine.
---

# Testing the setup

Never run setup, bootstrap, restore, apply-* or install-* scripts, or package installs, on this machine. A PreToolUse hook catches common forms; it is not a safety boundary.

## Three layers

| Layer | Runs on | Proves | Does not prove |
|---|---|---|---|
| 1. Syntax (`scripts-parse`, check-powershell hook) | this machine, read only | parses in 5.1, ASCII only | anything at run time |
| 2. Sandbox (`windows/test.ps1`) | this machine, temp folder, fake commands | setup flow, error handling, backup, restore | real installs |
| 3. GitHub Actions (`.github/workflows/windows.yml`) | disposable Windows VM | real installs, portable VS Code, restore | UAC, Docker Desktop, a bare machine |

The sandbox is redirection, not a VM: scripts run as the real user. Registry and network calls must be faked in `windows/test-fakes/prelude.ps1`.

## Run
```powershell
pwsh -NoProfile -File windows/test.ps1                   # both shells
pwsh -NoProfile -File windows/test.ps1 -Filter hook-*    # by scenario name, wildcard
pwsh -NoProfile -File windows/test.ps1 -Shell pwsh       # one shell
```

Run the full suite before committing; a failed scenario prints the path of its sandbox, which is kept for inspection (`calls.log`, `run.ps1`).

## Fake controls

Pass with `Invoke-Sandbox -Env`; lists are separated by `;`.

- `FAKE_FAIL`: packages, buckets, extensions, `scoop-installer` or `clone` that fail
- `FAKE_APPS`: DisplayName values in the fake registry
- `FAKE_NO_SYMLINK=1`: symlink creation is refused
- `FAKE_NO_WSL=1`: `wsl` fails

## Add a scenario

Add `'name' = { ... }` to `$Scenarios` in `windows/test.ps1`:

```powershell
$root = New-Sandbox -Tools 'scoop', 'git'
$r = Invoke-Sandbox -Root $root -Command '& .\windows\setup.ps1' -Env @{ FAKE_FAIL = 'main/maven' }
Assert-Equal 1 $r.ExitCode $r.Output
```
`$r` has `ExitCode`, `Output` and `Calls` (fake commands run). See it fail before implementing. A new external command needs a fake in `$FakeCommands` and its name in `-Tools`. Keep the file ASCII.

## GitHub Actions

Ask the user before any `git push`: the repo is public, and so are the logs.

```powershell
gh workflow run windows.yml --ref <branch>   # works once the workflow is on master
gh run watch
gh run view --log-failed
```

Before that, a pushed commit message containing `[full-setup]` triggers the real install job. Reproduce a failure in the sandbox before fixing it.
