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

$kept = @(Get-ChildItem -LiteralPath (Get-BackupDir) -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'backup.json*' })
if ($kept) {
    Write-Host 'Copies kept:'
    $kept | ForEach-Object { Write-Host "  $($_.FullName)" }
}

Write-Host @'

Installed tools stay. Before handing the machine back, sign out of your accounts:
  gh auth logout
  codex logout
  /logout in Claude Code
  Chrome and Postman
  Windows Credential Manager: remove git:https://github.com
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
