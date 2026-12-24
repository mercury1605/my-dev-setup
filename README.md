# My Dev Setup

One command to set up a Windows 10/11 dev machine, new or borrowed, and one command to give it back with its own Git and VS Code config. Needs an internet connection; works in Windows PowerShell 5.1 and PowerShell 7.

## Commands

New machine, pasted into a PowerShell window:

```powershell
irm https://raw.githubusercontent.com/mercury1605/my-dev-setup/master/bootstrap.ps1 | iex
```

It installs Scoop and Git if missing, clones this repo to `~\my-dev-setup` (an existing folder is reused, without `git pull`) and runs the setup.

Already cloned:

```powershell
powershell -ExecutionPolicy Bypass -File windows/setup.ps1
```

Give the machine back, from any folder (if you cloned somewhere else, use that path):

```powershell
powershell -ExecutionPolicy Bypass -File "$HOME\my-dev-setup\windows\restore.ps1"
```

Setup prints what it installed, what was already there and what failed. It can be run again: it installs only what is missing, but applies the config again. A config file that was copied rather than linked, and edited since, is replaced by the repo's version; the edited file is kept under a timestamped name in `~\.my-dev-setup\backup`. Without VS Code on the machine, its settings are reported as failed and not written. The log is `logs/setup.log`.

## Tools

The list is [`windows/packages.txt`](windows/packages.txt), plus Docker Desktop through winget.

| Tool | Package |
|---|---|
| Git | `main/git` |
| Node LTS with npm, pnpm | `main/nodejs-lts`, `main/pnpm` |
| Python | `main/python` |
| JDK 21 | `java/temurin21-jdk` |
| Maven, Gradle | `main/maven`, `main/gradle` |
| GitHub CLI | `main/gh` |
| Claude Code, Codex, herdr | `main/claude-code`, `main/codex`, `main/herdr` |
| VS Code, IntelliJ IDEA | `extras/vscode`, `extras/idea` |
| Chrome, DBeaver, Postman | `extras/googlechrome`, `extras/dbeaver`, `extras/postman` |
| JetBrainsMono Nerd Font | `nerd-fonts/JetBrainsMono-NF` |
| Docker Desktop | winget `Docker.DockerDesktop` |

A tool that is already on the machine is left alone, whether Scoop or something else installed it.

Setup also installs the extensions of `vscode/extensions.txt` and applies `git/.gitconfig`, `vscode/settings.json` and `vscode/keybindings.json`.

## By hand

- **Docker**: needs administrator rights and WSL2. If setup reports it, run `wsl --install` as Administrator, restart and run setup again.
- **Sign in**: `gh auth login`, Claude Code, Codex, Chrome, Postman.
- **Execution policy**: Scoop needs `RemoteSigned` for the current user. Setup sets it when neither the current user nor the machine has a policy, or it is `Restricted`. A Group Policy still wins over it. If setup warns about the policy, scripts may not run in a new shell.

## Restore: what to know

- The config files may be symlinks into the cloned folder, so restore **before** deleting it. Through a link, edits in VS Code or by `git config --global` change the repo.
- The originals are in `~\.my-dev-setup\backup` until restored.
- Tools stay installed.
- VS Code extensions stay too. Setup lists the ones it installed itself in `~\.my-dev-setup\backup\installed-extensions.txt`, and restore prints a `code --uninstall-extension` command for each. Removing an extension pack also removes the extensions in it, even ones that were there before setup. The list is kept, also over several runs of setup, until you delete it.
- Sign out only where you signed in: on a borrowed machine, `gh` and the `git:https://github.com` credential may be the owner's.
- Read-only and hidden attributes are not restored.
- If `Code\User` is itself a junction, the file behind it is replaced and restored.
- If the share behind an original link is gone, the content is still in `~\.my-dev-setup\backup`.
- Setup may set the current user's execution policy to `RemoteSigned`; restore does not undo it. To undo: `Set-ExecutionPolicy Undefined -Scope CurrentUser`.

## Known limits of setup

- Config files are links into this repo only with Developer Mode or administrator rights. Otherwise they are copies: edits in VS Code or by `git config --global` do not reach the repo, and a `git pull` has no effect until setup runs again.
- `scoop install` first updates Scoop and its buckets, also on a borrowed machine. It does not update the owner's apps.
- If the installation of Scoop itself was interrupted, a partial `~\scoop` folder blocks the next run. Delete it only if there is no `scoop` command and no `~\scoop\shims\scoop.ps1`: in a working Scoop, that folder holds the installed apps and their data.

## Add a tool

Add one line to `windows/packages.txt`:

```text
bucket/name | command | installed app name
```

`command` and `installed app name` (a `-like` pattern for Windows' list of installed software) may be empty; they are how a copy installed without Scoop is found. Keep Git first.

## Test

```powershell
pwsh -NoProfile -File windows/test.ps1
```

Runs setup, bootstrap and restore in a temporary folder with fake commands, on Windows PowerShell 5.1 and PowerShell 7. It installs nothing and does not touch your config.
