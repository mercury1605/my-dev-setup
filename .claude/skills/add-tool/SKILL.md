---
name: add-tool
description: Use when adding a tool, app, CLI or font to the Windows setup, or changing an entry in windows/packages.txt.
---

# Adding a tool

Never run `scoop install` on this machine; read the manifest instead.

1. Find the manifest, read only, in this order: `bucket/<name>.json` in `ScoopInstaller/Main`, `ScoopInstaller/Extras`, `ScoopInstaller/Java`, `matthewjberger/scoop-nerd-fonts` (raw.githubusercontent.com, branch `master`).
2. Read these keys, including the `architecture.64bit` overrides:
   - `bin`, `env_add_path`: which commands reach PATH
   - `shortcuts`: whether it is a GUI app
   - `persist`, `env_set`: where its data and config go
   - `installer`, `pre_install`, `post_install`, `notes`: side effects and manual steps
3. If `persist` or `env_set` moves where the app keeps its config, tell the user before adding it. VS Code is the example: Scoop's copy is portable and reads `apps\vscode\current\data`, not `%APPDATA%\Code`.
4. Choose the columns:
   - `command`: a `.exe`, `.cmd`, `.bat` or `.ps1` name that is on PATH after install, without extension. Leave empty if there is none.
   - `installed app name`: a `-like` pattern for the DisplayName under the registry Uninstall keys, so a copy installed without Scoop counts. Leave empty for CLIs and fonts.
5. Add one line to `windows/packages.txt`: `bucket/name | command | installed app name`. Git stays first, since adding buckets needs it.
6. Only when no bucket has the package, write `windows/install-<name>.ps1` and add its name to the step list in `windows/setup.ps1` (see below).
7. Run `pwsh -NoProfile -File windows/test.ps1`. `list-parses` and `install-fresh` check the package count; update both.
8. Update the tool list in `README.md`.

## A custom install script

Copy the shape of `windows/install-docker.ps1`:

- `$ErrorActionPreference = 'Stop'`, ASCII only, dot-source `lib.ps1`.
- Detect with `Test-ToolInstalled` before installing.
- Emit only `New-Result` objects (`Installed`, `Present`, `Failed` with `-Detail`). Send external command output to `Out-Host`, or it becomes part of the results.
- `exit 0`, or `exit 1` after a `Failed` result.
- Fake any new external command in `windows/test.ps1`.
