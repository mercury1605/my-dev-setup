---
name: test-setup
description: Use after editing windows/, bootstrap.ps1, git/ or vscode/, or when you need to know whether setup works. Tests setup, restore and the Claude Code hooks without touching the real machine.
---

# Testing the setup

Never run setup, bootstrap, restore, apply-* or install-* scripts, or package installs, on this machine. A PreToolUse hook catches common forms; it is not a safety boundary.

## Three layers

| Layer | Runs on | Proves | Does not prove |
|---|---|---|---|
| 1. Static (`scripts-parse`, check-powershell hook) | this machine, read only | parses, ASCII only; `scripts-parse` also rejects calls the sandbox cannot contain | anything at run time |
| 2. Sandbox (`windows/test.ps1`) | this machine, temp folder, fake commands | bootstrap and setup flow, error handling, backup, restore | real installs |
| 3. GitHub Actions (`.github/workflows/windows.yml`) | disposable Windows VM | `checks`: the sandbox suite with a real symlink; `full-setup`: real installs, portable VS Code, restore | UAC, Docker Desktop, a bare machine |

The sandbox is redirection, not a VM: scripts run as the real user. Registry and network calls must be faked in `windows/test-fakes/prelude.ps1`. Child processes do not get those fakes, so scripts call each other with `&`.

## Run
```powershell
pwsh -NoProfile -File windows/test.ps1                   # both shells
pwsh -NoProfile -File windows/test.ps1 -Filter hook-*    # by scenario name, wildcard
pwsh -NoProfile -File windows/test.ps1 -Shell pwsh       # one shell
```

Run the full suite before committing; a failed scenario prints the path of its sandbox, which is kept for inspection (`calls.log`, `run.ps1`).

## Fake controls

Pass with `Invoke-Sandbox -Env`; lists are separated by `;`.

- `FAKE_FAIL`: packages, buckets, extensions, `list-extensions`, `Docker.DockerDesktop`, `scoop-installer` or `clone` that fail; `silent:<package>` exits 0 without installing, `throw:<package>` throws, `rm:<bucket>` makes `scoop bucket rm` throw
- `FAKE_APPS`: DisplayName values in the fake registry
- `FAKE_NO_SYMLINK=1`: `New-Item` and `mklink` refuse to create symlinks
- `FAKE_NO_WSL=1`: `wsl` fails

## Add a scenario

Add `'name' = { ... }` to `$Scenarios` in `windows/test.ps1`:

```powershell
$root = New-Sandbox -Tools 'scoop', 'git'
$r = Invoke-Sandbox -Root $root -Command '& .\windows\setup.ps1' -Env @{ FAKE_FAIL = 'main/maven' }
Assert-True ($r.Output -match '(?m)^  maven  ') $r.Output
```
`$r` has `ExitCode`, `Output` and `Calls` (fake commands run). See it fail before implementing. A new external command needs a fake in `$FakeCommands` and its name in `-Tools`. Keep the file ASCII.

## GitHub Actions

`checks` runs on every push and pull request; `full-setup` only on a manual run or a push whose last commit message contains `[full-setup]`. Ask the user before any `git push`: the repo is public, and so are the logs.

```powershell
gh workflow run windows.yml --ref <branch>   # works once the workflow is on master
gh run watch
gh run view --log-failed
```

Reproduce a failure in the sandbox before fixing it.
