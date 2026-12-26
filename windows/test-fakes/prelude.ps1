# Dot-sourced before every sandboxed command. Replaces cmdlets that would touch
# the registry or the network. Child processes started by a script do not get these.
foreach ($path in $HOME, $env:USERPROFILE, $env:APPDATA) {
    if (-not $env:FAKE_ROOT -or -not "$path".StartsWith("$env:FAKE_ROOT\", [StringComparison]::OrdinalIgnoreCase)) {
        throw "Not sandboxed: '$path'"
    }
}

# Per scope.
$global:FakePolicy = @{ CurrentUser = 'Undefined'; LocalMachine = 'Undefined' }

function Write-FakeCall([string]$Line) {
    Add-Content -LiteralPath $env:FAKE_LOG -Value $Line -Encoding UTF8
}

function Set-ExecutionPolicy {
    param([Parameter(Position = 0)]$ExecutionPolicy, $Scope, [switch]$Force)
    Write-FakeCall "Set-ExecutionPolicy $ExecutionPolicy $Scope"
    $global:FakePolicy["$Scope"] = "$ExecutionPolicy"
}

function Get-ExecutionPolicy {
    param([Parameter(Position = 0)]$Scope, [switch]$List)
    $global:FakePolicy["$Scope"]
}

function Invoke-RestMethod {
    param([Parameter(Position = 0)]$Uri, $OutFile)
    Write-FakeCall "Invoke-RestMethod $Uri"
    if (-not $OutFile) { throw 'Fake Invoke-RestMethod only supports -OutFile' }
    Set-Content -LiteralPath $OutFile -Value @'
param([switch]$RunAsAdmin)
Add-Content -LiteralPath $env:FAKE_LOG -Value 'scoop-installer' -Encoding UTF8
if (";$env:FAKE_FAIL;" -like '*;scoop-installer;*') { exit 1 }
# The real installer refuses a Scoop folder that is not empty.
if (Get-ChildItem -LiteralPath "$env:USERPROFILE\scoop" -Force -ErrorAction SilentlyContinue) { exit 1 }
$shims = "$env:USERPROFILE\scoop\shims"
New-Item -ItemType Directory -Force $shims | Out-Null
Copy-Item -LiteralPath "$env:FAKE_ROOT\fakes\scoop.ps1" $shims
# Scoop comes with its main bucket.
$main = "$env:USERPROFILE\scoop\buckets\main\bucket"
New-Item -ItemType Directory -Force $main | Out-Null
Set-Content -LiteralPath "$main\app.json" -Value '{}'
exit 0
'@
}

function Get-ItemProperty {
    $apps = @("$env:FAKE_APPS" -split ';')
    if (Test-Path -LiteralPath "$env:FAKE_ROOT\fake-apps.txt") {
        $apps += Get-Content -LiteralPath "$env:FAKE_ROOT\fake-apps.txt"
    }
    $apps | Where-Object { $_ } | ForEach-Object { [pscustomobject]@{ DisplayName = $_.Trim() } }
}

# Registry keys that exist. A new Windows user has no key for fonts.
$global:FakeKeys = @()

function Test-Path {
    if ("$args" -match '(HK\w+:\S.*)') { return $global:FakeKeys -contains $Matches[1] }
    Microsoft.PowerShell.Management\Test-Path @args
}

# A simple function, so @args keeps dynamic parameters such as -Target.
function New-Item {
    if ("$args" -match '(HK\w+:\S.*)') {
        Write-FakeCall "New-Item $($Matches[1])"
        $global:FakeKeys += $Matches[1]
        return
    }
    if ($env:FAKE_NO_SYMLINK -eq '1' -and "$args" -match 'SymbolicLink') {
        for ($i = 0; $i -lt $args.Count - 1; $i++) {
            if ("$($args[$i])" -match '^-(ErrorAction|EA):?$') { $ErrorActionPreference = $args[$i + 1] }
        }
        # Non-terminating, like the real cmdlet without the symlink privilege.
        Write-Error 'Administrator privilege required for this operation.'
        return
    }
    Microsoft.PowerShell.Management\New-Item @args
}

function cmd {
    if ($env:FAKE_NO_SYMLINK -eq '1' -and "$args" -match 'mklink') {
        $global:LASTEXITCODE = 1
        return 'You do not have sufficient privilege to perform this operation.'
    }
    & "$env:WINDIR\System32\cmd.exe" @args
}
