# Installs the tools of packages.txt and emits one result per tool and per failed bucket.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

function Install-Package($Tool) {
    if (Test-ToolInstalled -Tool $Tool) { return New-Result -Name $Tool.Name -Status Present }
    Write-Host "Installing $($Tool.Name)..."
    try {
        $code = Invoke-Scoop -Arguments 'install', $Tool.Package
        # Scoop can exit 0 after a failed install.
        if ($code -eq 0 -and (Test-ToolInstalled -Tool $Tool)) { return New-Result -Name $Tool.Name -Status Installed }
        $detail = "scoop install $($Tool.Package) exited with $code and did not install it"
    } catch { $detail = $_.Exception.Message }
    New-Result -Name $Tool.Name -Status Failed -Detail $detail
}

$tools = Read-PackageList -Path "$PSScriptRoot\packages.txt"
Install-Scoop

# Git comes first: Scoop needs it to add buckets.
$git = $tools | Where-Object { $_.Name -eq 'git' }
$result = Install-Package $git
$result
if ($result.Status -eq 'Failed') { throw "Git is required: $($result.Detail)" }
$failed = $false

foreach ($bucket in $tools | ForEach-Object { $_.Package.Split('/')[0] } | Select-Object -Unique) {
    $folder = "$(Get-ScoopRoot)\buckets\$bucket"
    if (Test-Path -LiteralPath $folder) { continue }
    Write-Host "Adding Scoop bucket $bucket..."
    try {
        $code = Invoke-Scoop -Arguments 'bucket', 'add', $bucket
        if ($code -eq 0 -and (Test-Path -LiteralPath $folder)) { continue }
        $detail = "scoop bucket add $bucket exited with $code"
    } catch { $detail = $_.Exception.Message }
    $failed = $true
    New-Result -Name $bucket -Status Failed -Detail $detail
}

foreach ($tool in $tools | Where-Object { $_.Name -ne 'git' }) {
    $result = Install-Package $tool
    if ($result.Status -eq 'Failed') { $failed = $true }
    $result
}
exit [int]$failed
