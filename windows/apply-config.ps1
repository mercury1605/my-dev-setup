# Applies the config of this repo and emits one result per file. restore.ps1 undoes it.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

# An unreadable backup.json stops everything, not just one file.
$null = Get-BackupEntries

# Without VS Code its folder is unknown. Scoop's copy, once installed, would also take our
# settings over from %APPDATA%, and the next run would back them up as the owner's.
$vscode = Test-ToolInstalled -Tool ([pscustomobject]@{ Name = 'vscode'; Command = 'code'; App = 'Microsoft Visual Studio Code*' })

$failed = $false
foreach ($file in Get-ConfigFiles) {
    $name = Split-Path $file.Source -Leaf
    try {
        if (-not $vscode -and (Split-Path (Split-Path $file.Source) -Leaf) -eq 'vscode') { throw 'VS Code is not installed' }
        Install-ConfigFile -Source $file.Source -Destination $file.Destination
        New-Result -Name $name -Status Installed
    } catch {
        $failed = $true
        New-Result -Name $name -Status Failed -Detail $_.Exception.Message
    }
}
exit [int]$failed
