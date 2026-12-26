# My Dev Setup

One command to set up a Windows 10/11 dev machine, new or borrowed, and one command to give it back with its own Git and VS Code config. Works in Windows PowerShell 5.1 and PowerShell 7.

It installs the tools in [`windows/packages.txt`](windows/packages.txt) through Scoop, Docker Desktop through winget and the extensions in [`vscode/extensions.txt`](vscode/extensions.txt), then applies `git/.gitconfig` and the VS Code settings and keybindings. Tools that are already on the machine are left alone.

## New machine

1. Docker needs WSL2. In PowerShell as Administrator, then restart:

   ```powershell
   wsl --install
   ```

   If WSL reports that virtualization is not enabled, turn it on in the BIOS/UEFI.

2. Choose the terminal. As Administrator, the config files become links into this repo, so edits in VS Code or by `git config --global` show up in `git status`. Without administrator rights they are normally copies, and edits stay on the machine.

3. Run the setup. It clones this repo to `~\my-dev-setup`:

   ```powershell
   irm https://raw.githubusercontent.com/mercury1605/my-dev-setup/main/bootstrap.ps1 | iex
   ```

4. Read the summary. If something failed, fix it and run the command under [Update](#update).

5. Sign in: `gh auth login`, Claude Code, Codex, Chrome, Postman.

## Update

```powershell
git -C "$HOME\my-dev-setup" pull
powershell -ExecutionPolicy Bypass -File "$HOME\my-dev-setup\windows\setup.ps1"
```

This installs only what is missing and applies the config again. A copied config file you edited is replaced by the repo's version; your edit is kept in `~\.my-dev-setup\backup`.

## Give the machine back

1. Put the original config back. Do this **before** deleting the folder, because the config files may be links into it:

   ```powershell
   powershell -ExecutionPolicy Bypass -File "$HOME\my-dev-setup\windows\restore.ps1"
   ```

2. Remove the VS Code extensions you do not want to leave, with the commands it prints. Removing an extension pack also removes the extensions in it, even ones that were there before setup.

3. Sign out where you signed in: `gh`, Codex, Claude Code, Chrome, Postman, and `git:https://github.com` in Windows Credential Manager. Leave the owner's accounts alone.

4. Check that restore did not report anything as not restored, then delete `~\my-dev-setup`. `~\.my-dev-setup\backup` may still hold copies of edited config files; restore lists them.

Installed tools stay. So does the execution policy, if setup changed it; to undo that, run `Set-ExecutionPolicy Undefined -Scope CurrentUser`.

## Add a tool

Add one line to `windows/packages.txt`, below Git:

```text
bucket/name | command | installed app name
```

The last two may be empty. They find a copy installed without Scoop: `command` on PATH, `installed app name` (a `-like` pattern) in Windows' list of installed software.

## Troubleshooting

The log is `~\my-dev-setup\logs\setup.log`.

- **Docker failed**: run `wsl --install` as Administrator, restart, then run setup again.
- **winget is missing**: Windows sets it up in the background after the first sign-in. Wait a few minutes, or update App Installer in the Microsoft Store, then run setup again.
- **`scoop` does not run in a new terminal**: scripts are blocked. Setup sets the execution policy to `RemoteSigned` for the current user when none is set, but a Group Policy wins over it.
- **Scoop does not install after an interrupted run**: a partial `~\scoop` folder is in the way. Delete it only if there is no `scoop` command and no `~\scoop\shims\scoop.ps1`; in a working Scoop, that folder holds the installed apps and their data.
- **VS Code settings failed**: they are written only when VS Code is installed. Fix that first, then run setup again.

## Test

```powershell
pwsh -NoProfile -File windows/test.ps1
```

Runs setup, bootstrap and restore in a temporary folder with fake commands, in both PowerShell versions. It installs nothing and does not touch your config.
