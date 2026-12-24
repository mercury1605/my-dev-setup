# Puts the config back as it was before apply-config.ps1 first ran.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

try {
    $count = @(Get-BackupEntries).Count
    $failed = @(Restore-ConfigFiles)
    $left = @(Get-BackupEntries).Count
} catch {
    Write-Host $_.Exception.Message
    exit 1
}
if ($count -eq 0) { Write-Host 'Nothing to restore' } else { Write-Host "Restored $($count - $failed.Count) of $count config files" }

$record = Get-ExtensionRecord
$kept = @(Get-ChildItem -LiteralPath (Get-BackupDir) -File -Force -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -notlike 'backup.json*' -and $_.Name -ne [IO.Path]::GetFileName($record) })
if ($kept) {
    Write-Host 'Copies kept:'
    $kept | ForEach-Object { Write-Host "  $($_.FullName)" }
}

# Printed, not removed: what leaves the owner's editor is their choice.
try {
    $lines = @(if (Test-FileExists $record) { [IO.File]::ReadAllLines($record) | Where-Object { $_ } })
    # The commands are meant to be pasted, so nothing but an extension id gets into one.
    $id = '^[a-z0-9][a-z0-9-]*\.[a-z0-9][a-z0-9-]*$'
    if ($lines -notmatch $id) { Write-Host "`nLeft out lines of $record that are not extension ids" }
    $ids = @($lines -match $id | Select-Object -Unique)
    # VS Code refuses to remove an extension before the ones that depend on it.
    [array]::Reverse($ids)
    if ($ids) {
        Write-Host "`nVS Code extensions that setup installed. They stay unless you remove them:"
        $ids | ForEach-Object { Write-Host "  code --uninstall-extension $_" }
        Write-Host 'Removing an extension pack also removes the extensions in it, even ones that were there before setup.'
        Write-Host "This list is $record. Delete it when you are done."
    }
} catch { Write-Host "Could not read ${record}: $($_.Exception.Message)" }

Write-Host @'

Installed tools stay. Before handing the machine back, sign out where you signed in,
and leave the accounts of the owner alone:
  gh auth logout
  codex logout
  /logout in Claude Code
  Chrome and Postman
  Windows Credential Manager: remove git:https://github.com, if it is yours
'@

if ($failed) {
    Write-Host "`nNot restored:"
    $failed | ForEach-Object { Write-Host "  $_" }
}
if ($failed -or $left) {
    Write-Host "`nNot finished, run this script again."
    exit 1
}
exit 0
