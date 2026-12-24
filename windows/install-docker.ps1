# Installs Docker Desktop through winget and emits one result.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

# Piped input makes wsl non-interactive, so it cannot stop at a "press any key" prompt.
function Test-Wsl {
    if (-not (Get-Command wsl -ErrorAction SilentlyContinue)) { return $false }
    '' | wsl --status | Out-Null
    $LASTEXITCODE -eq 0
}

$docker = [pscustomobject]@{ Name = 'docker'; Command = 'docker'; App = 'Docker Desktop' }
if (Test-ToolInstalled -Tool $docker) { New-Result -Name docker -Status Present; exit 0 }

$detail = if (-not (Test-Wsl)) {
    "Run 'wsl --install' as Administrator, restart, then run setup again"
} elseif (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    'winget is missing. Install Docker Desktop from https://www.docker.com/products/docker-desktop/'
} else {
    Write-Host 'Installing Docker Desktop...'
    winget install --id Docker.DockerDesktop -e --source winget --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Host
    # docker may not be on PATH yet, so the exit code decides.
    if ($LASTEXITCODE -ne 0) { "winget install exited with $LASTEXITCODE" }
}

if ($detail) { New-Result -Name docker -Status Failed -Detail $detail; exit 1 }
New-Result -Name docker -Status Installed
exit 0
