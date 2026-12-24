param(
    [string]$Filter = '*',
    [ValidateSet('both', 'powershell', 'pwsh')][string]$Shell = 'both'
)
$ErrorActionPreference = 'Stop'

$Repo = Split-Path $PSScriptRoot
$Current = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Assert-Equal($Expected, $Actual, [string]$Message) {
    if ($Expected -ne $Actual) { throw "$Message (expected '$Expected', got '$Actual')" }
}

# Fake native commands. %~1 keeps quoted and unquoted arguments alike.
$FakeCommands = @{
    git = @'
if not "%~1"=="clone" exit /b 0
echo ;%FAKE_FAIL%;| findstr /l /i /c:";clone;" >nul && exit /b 1
xcopy /e /i /q /y "%FAKE_ROOT%\repo" "%~3" >nul
'@
    code = @'
if "%~1"=="--list-extensions" if exist "%FAKE_ROOT%\extensions" type "%FAKE_ROOT%\extensions"
if not "%~1"=="--install-extension" exit /b 0
echo ;%FAKE_FAIL%;| findstr /l /i /c:";%~2;" >nul && exit /b 1
>>"%FAKE_ROOT%\extensions" echo %~2
exit /b 0
'@
    winget = @'
if not "%~1"=="install" exit /b 0
echo ;%FAKE_FAIL%;| findstr /l /i /c:";Docker.DockerDesktop;" >nul && exit /b 1
echo %*| findstr /l /i "Docker.DockerDesktop" >nul && >>"%FAKE_ROOT%\fake-apps.txt" echo Docker Desktop
exit /b 0
'@
    wsl = @'
if "%FAKE_NO_WSL%"=="1" exit /b 1
exit /b 0
'@
}

function New-Sandbox {
    param(
        [string[]]$Tools = @('scoop', 'git', 'code', 'winget', 'wsl'),
        [string]$HomeName = 'home'
    )
    $root = Join-Path $env:TEMP "mds-$([IO.Path]::GetRandomFileName().Replace('.', ''))"
    $script:Sandboxes += $root
    $userHome = "$root\$HomeName"
    $null = New-Item -ItemType Directory -Force "$userHome\AppData\Roaming", "$userHome\AppData\Local",
        "$root\bin", "$root\fakes", "$root\repo", "$root\tmp"
    foreach ($item in 'git', 'vscode', 'windows', 'bootstrap.ps1') {
        if (Test-Path -LiteralPath "$Repo\$item") {
            Copy-Item -LiteralPath "$Repo\$item" "$root\repo" -Recurse
        }
    }

    Copy-Item -LiteralPath "$PSScriptRoot\test-fakes\scoop.ps1" "$root\fakes"
    foreach ($name in $FakeCommands.Keys) {
        $header = "@echo off`r`n>>`"%FAKE_LOG%`" echo $name %*`r`n"
        Set-Content -LiteralPath "$root\fakes\$name.cmd" -Value ($header + $FakeCommands[$name]) -Encoding Ascii
    }
    # wsl.exe is in System32, so the fake is always needed to keep it unreachable.
    foreach ($name in @($Tools) + 'wsl') {
        if ($name -eq 'scoop') {
            $null = New-Item -ItemType Directory -Force "$userHome\scoop\shims"
            Copy-Item -LiteralPath "$root\fakes\scoop.ps1" "$userHome\scoop\shims"
        } else {
            Copy-Item -LiteralPath "$root\fakes\$name.cmd" "$root\bin" -Force
        }
    }
    Set-Content -LiteralPath "$root\home-name" -Value $HomeName -Encoding UTF8
    $root
}

function Invoke-Sandbox {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Command,
        [hashtable]$Env = @{}
    )
    $userHome = Join-Path $Root (Get-Content -LiteralPath "$Root\home-name" -Encoding UTF8)
    $log = "$Root\calls.log"
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log }

    # UTF-8 with BOM, or 5.1 misreads non-ASCII paths.
    $run = @"
[Console]::OutputEncoding = New-Object Text.UTF8Encoding `$false
trap { [Console]::Out.WriteLine((`$_ | Out-String)); exit 1 }
. '$Root\repo\windows\test-fakes\prelude.ps1'
$Command
"@
    [IO.File]::WriteAllText("$Root\run.ps1", $run, (New-Object Text.UTF8Encoding $true))

    $info = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$Root\run.ps1`""
    $info.WorkingDirectory = "$Root\repo"
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $info.StandardErrorEncoding = [Text.Encoding]::UTF8
    $vars = $info.EnvironmentVariables
    foreach ($name in @($vars.Keys) -match '^(FAKE_|SCOOP)') { $vars.Remove($name) }
    $vars['FAKE_ROOT'] = $Root
    $vars['FAKE_LOG'] = $log
    $vars['USERPROFILE'] = $userHome
    $vars['HOME'] = $userHome
    $vars['HOMEDRIVE'] = $userHome.Substring(0, 2)
    $vars['HOMEPATH'] = $userHome.Substring(2)
    $vars['APPDATA'] = "$userHome\AppData\Roaming"
    $vars['LOCALAPPDATA'] = "$userHome\AppData\Local"
    $vars['TEMP'] = "$Root\tmp"
    $vars['TMP'] = "$Root\tmp"
    $path = "$Root\bin"
    # An installed Scoop has its shims on PATH; a fresh install must add them itself.
    if (Test-Path -LiteralPath "$userHome\scoop\shims") { $path += ";$userHome\scoop\shims" }
    $vars['PATH'] = "$path;$env:WINDIR\System32;$env:WINDIR"
    if ($Current -eq 'powershell') { $vars['PSModulePath'] = "$env:WINDIR\System32\WindowsPowerShell\v1.0\Modules" }
    foreach ($name in $Env.Keys) { $vars[$name] = $Env[$name] }

    $child = Start-Child $info
    $timedOut = -not $child.Process.WaitForExit(45000)
    if ($timedOut) {
        # The whole tree: grandchildren keep the output pipes open.
        & "$env:WINDIR\System32\taskkill.exe" /t /f /pid $child.Process.Id | Out-Null
        $child.Process.WaitForExit()
    }
    $output = $child.Out.Result + $child.Err.Result
    if ($timedOut) { $output += "`nTIMEOUT after 45s" }
    [pscustomobject]@{
        ExitCode = if ($timedOut) { -1 } else { $child.Process.ExitCode }
        Output   = $output
        Calls    = @(if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Encoding UTF8 | ForEach-Object { $_.TrimEnd() } })
    }
}

# Tasks add scenarios here. Throw 'SKIP: <reason>' to skip one.
$Scenarios = [ordered]@{
    'sandbox-is-isolated' = {
        $root = New-Sandbox
        $r = Invoke-Sandbox -Root $root -Command '"H=$HOME"; "A=$env:APPDATA"; "G=$((Get-Command git).Source)"; Set-ExecutionPolicy RemoteSigned -Scope CurrentUser'
        Assert-Equal 0 $r.ExitCode $r.Output
        foreach ($k in 'H', 'A', 'G') { Assert-True ($r.Output -match "(?m)^$k=$([regex]::Escape($root))") "$k escapes sandbox" }
        Assert-True (($r.Calls -join "`n") -match 'Set-ExecutionPolicy') 'policy call must be faked'
    }
    'sandbox-reports-exit-code' = {
        Assert-Equal 3 (Invoke-Sandbox -Root (New-Sandbox) -Command 'exit 3').ExitCode 'exit code'
    }
    'sandbox-refuses-real-home' = {
        $r = Invoke-Sandbox -Root (New-Sandbox) -Command '"ran"' -Env @{ APPDATA = $env:APPDATA }
        Assert-True ($r.ExitCode -ne 0) 'must fail'
        Assert-True ($r.Output -notmatch '(?m)^ran') 'command must not run'
    }
    'sandbox-fakes' = {
        $root = New-Sandbox -Tools @() -HomeName "Nguy$([char]0x1EC5)n V$([char]0x0103)n A"
        $command = @'
$ErrorActionPreference = 'Stop'
"before=$([bool](Get-Command scoop, git, code, winget -ErrorAction SilentlyContinue))"
"policy=$(Get-ExecutionPolicy -Scope CurrentUser)"
Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force
"policy=$(Get-ExecutionPolicy -Scope CurrentUser)"
Invoke-RestMethod https://get.scoop.sh -OutFile "$env:TEMP\installer.ps1"
& "$env:TEMP\installer.ps1" -RunAsAdmin
$env:PATH += ";$HOME\scoop\shims"
scoop bucket add extras; "bucket-without-git=$LASTEXITCODE"
scoop install main/git; "git=$LASTEXITCODE"
scoop bucket add extras; "bucket=$LASTEXITCODE"
scoop bucket add extras; "bucket-again=$LASTEXITCODE"
scoop install main/maven; "maven=$LASTEXITCODE $(Test-Path "$HOME\scoop\apps\maven")"
scoop install extras/vscode
$code = "$HOME\scoop\apps\vscode\current\bin\code.cmd"
"data=$(Test-Path "$HOME\scoop\apps\vscode\current\data")"
& $code --install-extension a.ok; "ext=$LASTEXITCODE"
& $code --install-extension a.bad; "ext-bad=$LASTEXITCODE"
"list=$((& $code --list-extensions) -join ',')"
git clone https://example.invalid/repo.git "$HOME\clone"; "clone=$LASTEXITCODE $(Test-Path "$HOME\clone\git\.gitconfig")"
"apps=$((Get-ItemProperty HKCU:\x).DisplayName -join ',')"
try { New-Item -ItemType SymbolicLink -Path "$HOME\link" -Target $code -ErrorAction Stop | Out-Null; 'link=made' } catch { 'link=refused' }
wsl --status; "wsl=$LASTEXITCODE"
'@
        $r = Invoke-Sandbox -Root $root -Command $command -Env @{ FAKE_FAIL = 'main/maven;a.bad'; FAKE_APPS = 'Postman x64 1;Other'; FAKE_NO_SYMLINK = '1'; FAKE_NO_WSL = '1' }
        foreach ($line in 'before=False', 'policy=Undefined', 'policy=RemoteSigned', 'bucket-without-git=1', 'git=0', 'bucket=0', 'bucket-again=2',
            'maven=1 False', 'data=True', 'ext=0', 'ext-bad=1', 'list=a.ok', 'clone=0 True', 'apps=Postman x64 1,Other', 'link=refused', 'wsl=1') {
            Assert-True ($r.Output -match "(?m)^$([regex]::Escape($line))\r?$") "missing '$line' in:`n$($r.Output)"
        }
        Assert-True ($r.Calls -contains 'scoop install main/git') ($r.Calls -join "`n")

        $root = New-Sandbox
        $r = Invoke-Sandbox -Root $root -Command 'winget install --id Docker.DockerDesktop -e; (Get-ItemProperty HKCU:\x).DisplayName'
        Assert-True ($r.Output -match '(?m)^Docker Desktop') "docker not detected: $($r.Output)"
        $r = Invoke-Sandbox -Root $root -Command '(Get-ItemProperty HKCU:\x).DisplayName; (Get-Command scoop).Source'
        Assert-True ($r.Output -match '(?m)^Docker Desktop') 'docker must stay detected on the next run'
        Assert-True ($r.Output -match [regex]::Escape("$root\home\scoop\shims\scoop.ps1")) 'preinstalled scoop on PATH'
        Assert-Equal 0 $r.Calls.Count 'Calls must only hold the last invocation'
    }
    'scripts-parse' = {
        $files = Get-ChildItem -LiteralPath $Repo -Recurse -Force -Filter *.ps1 |
            Where-Object { $_.FullName.Substring($Repo.Length) -notmatch '^\\(\.git|\.superpowers)\\' }
        $bad = foreach ($file in $files) {
            $errors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errors)
            if ($errors) { "$($file.FullName): $($errors[0].Message)" }
            if ([IO.File]::ReadAllBytes($file.FullName) -gt 127) { "$($file.FullName): non-ASCII" }
        }
        Assert-True (-not $bad) ($bad -join "`n")
    }
}

function Get-RealState {
    $files = "$env:USERPROFILE\.gitconfig", "$env:APPDATA\Code\User\settings.json", "$env:APPDATA\Code\User\keybindings.json"
    foreach ($file in $files) {
        $hash = if (Test-Path -LiteralPath $file) { (Get-FileHash -LiteralPath $file).Hash } else { 'absent' }
        "$file $hash"
    }
    "ExecutionPolicy $(Get-ExecutionPolicy -Scope CurrentUser)"
    "Path $([Environment]::GetEnvironmentVariable('Path', 'User'))"
}

function Start-Child([Diagnostics.ProcessStartInfo]$Info) {
    $Info.UseShellExecute = $false
    $Info.CreateNoWindow = $true
    $Info.RedirectStandardOutput = $true
    $Info.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($Info)
    @{ Process = $process; Out = $process.StandardOutput.ReadToEndAsync(); Err = $process.StandardError.ReadToEndAsync() }
}

$targets = @(if ($Shell -eq 'both') { 'powershell', 'pwsh' } else { $Shell })
if ($targets.Count -gt 1 -or $targets[0] -ne $Current) {
    $children = foreach ($target in $targets) {
        $command = Get-Command $target -ErrorAction SilentlyContinue
        if (-not $command) { Write-Host "SKIP $target *"; continue }
        $info = [Diagnostics.ProcessStartInfo]::new($command.Source)
        $info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Shell $target -Filter `"$Filter`""
        # A PSModulePath from the other edition breaks module loading.
        $info.EnvironmentVariables.Remove('PSModulePath')
        Start-Child $info
    }
    $exit = 0
    foreach ($child in $children) {
        $child.Process.WaitForExit()
        Write-Host -NoNewline ($child.Out.Result + $child.Err.Result)
        if ($child.Process.ExitCode -ne 0) { $exit = 1 }
    }
    exit $exit
}

$before = @(Get-RealState)
$failed = $false
$names = @($Scenarios.Keys | Where-Object { $_ -like $Filter })
if (-not $names) { "FAIL $Current no scenario matches '$Filter'"; $failed = $true }
foreach ($name in $names) {
    $script:Sandboxes = @()
    $keep = $false
    try {
        $null = & $Scenarios[$name]
        "PASS $Current $name"
    } catch {
        if ($_.Exception.Message -like 'SKIP:*') {
            "SKIP $Current $name"
        } else {
            $failed = $true
            $keep = $true
            "FAIL $Current $name"
            "  $($_.Exception.Message)"
        }
    }
    foreach ($root in $script:Sandboxes) {
        if ($keep) { "  sandbox kept: $root"; continue }
        try { Remove-Item -LiteralPath $root -Recurse -Force }
        catch { "  WARNING: could not remove $root : $($_.Exception.Message)" }
    }
}

$changed = Compare-Object $before @(Get-RealState)
if ($changed) {
    $failed = $true
    "FAIL $Current real-machine-untouched"
    $changed | ForEach-Object { "  $($_.SideIndicator) $($_.InputObject)" }
} else {
    "PASS $Current real-machine-untouched"
}
if ($failed) { exit 1 }
exit 0
