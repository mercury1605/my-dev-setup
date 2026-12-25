# Installs the tools, then applies the config. A rerun installs only what is missing but
# applies the config again: a copied (not linked) file you edited is replaced, and the edit
# is kept in ~\.my-dev-setup\backup. restore.ps1 puts the previous config back.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$logs = "$(Split-Path $PSScriptRoot)\logs"
$null = [IO.Directory]::CreateDirectory($logs)
$null = Start-Transcript -LiteralPath "$logs\setup.log" -Append

$results = New-Object Collections.ArrayList
try {
    foreach ($step in 'install-packages', 'install-docker', 'install-vscode-extensions', 'apply-config') {
        try {
            # Added one by one: what a step reported before it threw is kept.
            & "$PSScriptRoot\$step.ps1" | ForEach-Object { $null = $results.Add($_) }
        } catch {
            $null = $results.Add((New-Result -Name $step -Status Failed -Detail $_.Exception.Message))
            # Without Scoop and Git nothing else can work.
            if ($step -eq 'install-packages') { break }
        }
    }

    foreach ($status in 'Installed', 'Present', 'Failed') {
        $group = @($results | Where-Object { $_.Status -eq $status })
        if (-not $group) { continue }
        $title = if ($status -eq 'Present') { 'Already present' } else { $status }
        Write-Host "`n${title}:"
        $group | ForEach-Object { Write-Host "  $($_.Name)  $($_.Detail)".TrimEnd() }
    }
} finally { $null = Stop-Transcript }

exit [int][bool]($results | Where-Object { $_.Status -eq 'Failed' })
