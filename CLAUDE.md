# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

PowerShell bootstrap for a Windows 10/11 dev machine: installs tools through Scoop, then applies the Git and VS Code config stored in this repo. Scripts must stay compatible with Windows PowerShell 5.1.

## Commands

```powershell
./scripts/setup.ps1              # full setup; transcript appended to logs/setup.log
./scripts/install-node.ps1       # any module can also run on its own
```

There is no build, linter, or test suite. Syntax-check all scripts without running them:

```powershell
Get-ChildItem scripts/*.ps1 | % { $e=$null; $null=[System.Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$null,[ref]$e); $e }
```

This only catches parse errors, not calls to undefined commands.

Running these scripts changes the real machine: they install software and replace `~/.gitconfig` and `%APPDATA%\Code\User\settings.json`. Do not run them to verify an edit; use Windows Sandbox or a VM.

## Architecture

`setup.ps1` runs each module in a hardcoded order through `Invoke-SetupModule`. Order matters: Scoop provides every later install, and VS Code must exist before its extensions and settings.

- `install-*.ps1`: check `Get-Command <tool>`, and `scoop install` only if it is missing. A tool installed by other means counts as present, whatever its version.
- `apply-*.ps1`: move an existing real file to `<file>.bak`, then symlink to the repo copy, falling back to a copy when symlinks are not permitted. When linked, edits made in VS Code or by `git config --global` write straight into this repo.

To add a tool, create `scripts/install-xxx.ps1` and add an `Invoke-SetupModule` line to `setup.ps1`.

Failure handling to keep in mind when writing modules:

- `setup.ps1` sets `$ErrorActionPreference = "Stop"`, which modules inherit only when called from it, not when run alone.
- After each module, a non-zero `$LASTEXITCODE` aborts the setup. It reflects only the last native command or script exit code, so earlier failures in a module go unnoticed, and a harmless non-zero exit at the end is fatal.

## Config files

- `vscode/extensions.txt` is UTF-16 LE with a BOM. `Get-Content` handles it, but `grep` and similar tools do not.
- `vscode/settings.json` is JSONC (comments, trailing commas). Its Java runtime paths point to JDKs in `C:/Program Files/Java`, which `install-java.ps1` does not create (it installs Temurin 21 through Scoop).
- The README mentions `keybindings.json`, but the repo has none; `apply-vscode-settings.ps1` silently skips it.

## Known issues

`setup.ps1` cannot currently finish. Remove each entry once fixed:

- `install-scoop.ps1`: buckets are added before Git is installed, but `scoop bucket add` needs Git. The `Select-String "^$bucket$"` check also never matches, because `scoop bucket list` returns objects; re-adding an existing bucket exits with 2.
- `setup.ps1:128` calls `Refresh-Environment`, which is not defined anywhere.
- `setup.ps1:151` has a garbled `Stop-TranscriptWrite-Host`, followed by a duplicated footer.
- The connectivity check never fails: `Test-Connection -Quiet` returns `$false` instead of throwing.
- When the copy fallback is used, a second run overwrites the original `.bak` with the repo's copy.
