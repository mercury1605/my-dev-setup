# Shared functions. Dot-source it; it only defines them.

function Get-ScoopRoot {
    if ($env:SCOOP) { $env:SCOOP } else { "$env:USERPROFILE\scoop" }
}

function Read-PackageList([Parameter(Mandatory)][string]$Path) {
    # Collected first: a bad line must stop a pipeline before it gets any entry.
    $number = 0
    $list = foreach ($line in Get-Content -LiteralPath $Path) {
        $number++
        if ($line -match '^\s*(#|$)') { continue }
        $columns = @($line.Split('|') | ForEach-Object { $_.Trim() })
        if ($columns.Count -ne 3 -or $columns[0] -notmatch '^[^/\s]+/[^/\s]+$') { throw "packages.txt line ${number}: $line" }
        [pscustomobject]@{
            Package = $columns[0]
            Name    = $columns[0].Split('/')[1]
            Command = $columns[1]
            App     = $columns[2]
        }
    }
    $list
}

# True when the tool is there, whether Scoop or something else installed it.
function Test-ToolInstalled([Parameter(Mandatory)]$Tool) {
    if (Test-Path -LiteralPath "$(Get-ScoopRoot)\apps\$($Tool.Name)\current\install.json") { return $true }
    if ($Tool.Command) {
        $found = @(Get-Command $Tool.Command -CommandType Application, ExternalScript -All -ErrorAction SilentlyContinue)
        # The python.exe in WindowsApps only opens the Microsoft Store.
        if ($Tool.Command -eq 'python') { $found = @($found | Where-Object { $_.Source -notlike '*\Microsoft\WindowsApps\*' }) }
        if ($found.Count -gt 0) { return $true }
    }
    # An empty pattern must not reach -like.
    if (-not $Tool.App) { return $false }
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    [bool](Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like $Tool.App })
}

function New-Result {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('Installed', 'Present', 'Failed')][string]$Status,
        [string]$Detail
    )
    [pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail }
}

# Runs scoop and returns its exit code. Its output goes to the host, not the caller.
function Invoke-Scoop([Parameter(Mandatory)][string[]]$Arguments) {
    # Scoop writes to stderr on success too; that must not stop the caller.
    $ErrorActionPreference = 'Continue'
    # A missing command would leave the previous exit code, possibly 0.
    if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
        Write-Host "scoop is not on PATH; did not run: scoop $Arguments"
        return 1
    }
    scoop @Arguments | Out-Host
    $LASTEXITCODE
}
