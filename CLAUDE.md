# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

PowerShell setup for a Windows 10/11 dev machine, new or borrowed: installs tools through Scoop, applies the Git and VS Code config stored in this repo, and can put the previous config back.

## Commands

```powershell
pwsh -NoProfile -File windows/test.ps1                    # full suite, both shells
pwsh -NoProfile -File windows/test.ps1 -Filter setup-*    # by scenario name
```

There is no build or linter. Never run `bootstrap.ps1`, `windows/setup.ps1`, `restore.ps1`, `apply-*`, `install-*` or a package install on this machine: they change it. Test through the sandbox (skill `test-setup`).

## Architecture

- `bootstrap.ps1`: run by `irm | iex` in the user's terminal, so it cannot dot-source and must not `exit`. It repeats `Install-Scoop` of `lib.ps1`; keep the two in step. It calls `setup.ps1` in the same process.
- `windows/setup.ps1`: runs `install-packages`, `install-docker`, `install-vscode-extensions`, `apply-config`, then prints the summary. Transcript in `logs/setup.log`.
- `windows/lib.ps1`: functions only (detection, Scoop, config backup and restore).
- `windows/packages.txt`: the tools. Adding one: skill `add-tool`.

Each step emits `New-Result` objects (`Installed`, `Present`, `Failed`) and nothing else on the pipeline; send external output to `Out-Host`.

## Constraints

- Scripts run on Windows PowerShell 5.1 and PowerShell 7.
- `.ps1` files are ASCII only: 5.1 misreads UTF-8 without BOM.
- Every script that can run on its own sets `$ErrorActionPreference = 'Stop'`.
- Without Scoop or Git setup stops. Any other failure is recorded, setup continues and exits 1.
- The original backup of the owner's config is never overwritten.
- Read and write `backup.json` through `[IO.File]` as UTF-8: 5.1 `Set-Content` corrupts non-ASCII paths.

## Config files

- Config is symlinked, or copied without the symlink privilege. Through a link, edits in VS Code or by `git config --global` write into this repo.
- Scoop's VS Code is portable: settings are under `apps\vscode\current\data\user-data\User`, not `%APPDATA%\Code\User` (`Get-VsCodeUserDir`).
- `vscode/settings.json` is JSONC.

## Claude Code tooling

- Hooks in `.claude/`: one denies running setup or installs on this machine, one checks that edited `.ps1` files parse and are ASCII.
- Skills: `test-setup`, `add-tool`.
