# Applies the config of this repo and emits one result per file. restore.ps1 undoes it.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

# An unreadable backup.json stops everything, not just one file.
$null = Get-BackupEntries

$failed = $false
foreach ($file in Get-ConfigFiles) {
    $name = Split-Path $file.Source -Leaf
    try {
        Install-ConfigFile -Source $file.Source -Destination $file.Destination
        New-Result -Name $name -Status Installed
    } catch {
        $failed = $true
        New-Result -Name $name -Status Failed -Detail $_.Exception.Message
    }
}
exit [int]$failed
