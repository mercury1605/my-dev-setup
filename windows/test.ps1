param(
    [string]$Filter = '*',
    [ValidateSet('both', 'powershell', 'pwsh')][string]$Shell = 'both',
    # Internal: runs one scenario in this process, for Invoke-Pool.
    [string]$Worker,
    # Internal: the other shell's harness runs the hook scenarios.
    [switch]$SkipHooks
)
$ErrorActionPreference = 'Stop'

$Repo = Split-Path $PSScriptRoot
$Current = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Assert-Equal($Expected, $Actual, [string]$Message) {
    if ($Expected -is [array] -or $Actual -is [array] -or ($null -eq $Expected) -ne ($null -eq $Actual) -or "$Expected" -cne "$Actual") {
        if ($null -eq $Expected) { $Expected = '<null>' }
        if ($null -eq $Actual) { $Actual = '<null>' }
        throw "$Message (expected '$Expected', got '$Actual')"
    }
}

function Skip-Scenario([string]$Reason) {
    $skip = New-Object Exception $Reason
    $skip.Data['skip'] = $true
    throw $skip
}

function Invoke-Scenario([string]$Name, [scriptblock]$Body) {
    $script:Sandboxes = @()
    $keep = $false
    try {
        $null = & $Body
        "PASS $Current $Name"
    } catch {
        if ($_.Exception.Data['skip']) {
            "SKIP $Current $Name ($($_.Exception.Message))"
        } else {
            $keep = $true
            "FAIL $Current $Name"
            $_.Exception.Message -split '\r?\n' | ForEach-Object { "  $_" }
        }
    }
    foreach ($root in $script:Sandboxes) {
        if ($keep) { "  sandbox kept: $root"; continue }
        try { Remove-Item -LiteralPath $root -Recurse -Force }
        catch { "  WARNING: could not remove $root : $($_.Exception.Message)" }
    }
}

# Calls that redirection cannot keep inside the sandbox.
# ponytail: line regex, so a comment naming one is rejected too.
function Get-ForbiddenCalls([string]$Path) {
    $pattern = '(?<![\w$-])(Invoke-WebRequest|iwr|wget|(Set|New|Remove)-ItemProperty|setx|(reg|curl)(\.exe)?|wsl\.exe)(?![\w-])|SetEnvironmentVariable|GetFolderPath'
    $files = @(Get-ChildItem -Path "$Path\windows\*.ps1", "$Path\bootstrap.ps1" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne 'test.ps1' })
    if ($files) {
        $files | Select-String -Pattern $pattern | ForEach-Object { "$($_.Path):$($_.LineNumber): $($_.Matches[0].Value)" }
    }
}

# Waits for a child from Start-Child. The limit covers its output too: a
# background process keeps the pipes open after the child has exited.
function Wait-Child($Child, [int]$Seconds) {
    $process = $Child.Process
    $pipes = [Threading.Tasks.Task[]]@($Child.Out, $Child.Err)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $done = $process.WaitForExit($Seconds * 1000) -and
        [Threading.Tasks.Task]::WaitAll($pipes, [int][Math]::Max(0, $Seconds * 1000 - $clock.ElapsedMilliseconds))
    if (-not $done) {
        $since = $process.StartTime
        if (-not $process.HasExited) { $process.Kill() }
        Stop-Descendants $process.Id $since
        # ponytail: an orphan behind an exited parent is not found; give up on its output.
        $null = [Threading.Tasks.Task]::WaitAll($pipes, 5000)
    }
    $output = -join ($pipes | Where-Object { $_.IsCompleted } | ForEach-Object { $_.Result })
    if (-not $done) { $output += "`nTIMEOUT after ${Seconds}s`n" }
    @{ TimedOut = -not $done; Output = $output }
}

# Parents die before their children are listed, so they cannot start new ones.
# The creation time check guards against a reused parent id.
function Stop-Descendants([int]$Id, [datetime]$Since) {
    foreach ($item in Get-CimInstance Win32_Process -Filter "ParentProcessId=$Id") {
        if ($item.CreationDate -lt $Since) { continue }
        Stop-Process -Id $item.ProcessId -Force -ErrorAction SilentlyContinue
        Stop-Descendants $item.ProcessId $item.CreationDate
    }
}

# Fake native commands. %~1 keeps quoted and unquoted arguments alike.
$FakeCommands = @{
    git = @'
if not "%~1"=="clone" exit /b 0
echo ;%FAKE_FAIL%;| %SystemRoot%\System32\findstr.exe /l /i /c:";clone;" >nul && exit /b 1
%SystemRoot%\System32\xcopy.exe /e /i /q /y "%FAKE_ROOT%\repo" "%~3" >nul
'@
    code = @'
if not "%~1"=="--list-extensions" goto install
echo ;%FAKE_FAIL%;| %SystemRoot%\System32\findstr.exe /l /i /c:";list-extensions;" >nul && exit /b 1
if exist "%FAKE_ROOT%\extensions" type "%FAKE_ROOT%\extensions"
exit /b 0
:install
if not "%~1"=="--install-extension" exit /b 0
echo ;%FAKE_FAIL%;| %SystemRoot%\System32\findstr.exe /l /i /c:";%~2;" >nul && exit /b 1
>>"%FAKE_ROOT%\extensions" echo %~2
exit /b 0
'@
    winget = @'
if not "%~1"=="install" exit /b 0
echo ;%FAKE_FAIL%;| %SystemRoot%\System32\findstr.exe /l /i /c:";Docker.DockerDesktop;" >nul && exit /b 1
echo %*| %SystemRoot%\System32\findstr.exe /l /i "Docker.DockerDesktop" >nul && >>"%FAKE_ROOT%\fake-apps.txt" echo Docker Desktop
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
    # GitHub runners have a short name (RUNNER~1) in TEMP; Get-Item expands it.
    $root = Join-Path (Get-Item -LiteralPath $env:TEMP).FullName "mds-$([IO.Path]::GetRandomFileName().Replace('.', ''))"
    $script:Sandboxes += $root
    # A killed worker cannot clean up, so the pool needs the name beforehand.
    if ($env:MDS_TEST_CHILD -eq 'scenario') { [Console]::Out.WriteLine("  sandbox made: $root") }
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
    # Every Windows has wsl.exe, so every sandbox has the fake.
    foreach ($name in @($Tools) + 'wsl') {
        if ($name -eq 'scoop') {
            $null = New-Item -ItemType Directory -Force "$userHome\scoop\shims", "$userHome\scoop\buckets\main\bucket"
            Set-Content -LiteralPath "$userHome\scoop\buckets\main\bucket\app.json" -Value '{}'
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
        [hashtable]$Env = @{},
        [int]$TimeoutSeconds = 45
    )
    $userHome = Join-Path $Root (Get-Content -LiteralPath "$Root\home-name" -Encoding UTF8)
    $log = "$Root\calls.log"
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log }

    # UTF-8 with BOM, or 5.1 misreads non-ASCII paths.
    $run = @"
[Console]::OutputEncoding = New-Object Text.UTF8Encoding `$false
try { . '$Root\repo\windows\test-fakes\prelude.ps1' } catch { [Console]::Out.WriteLine((`$_ | Out-String)); exit 1 }
`$global:LASTEXITCODE = 0
$Command
exit `$LASTEXITCODE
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
    # No Windows folders: a real tool in them, such as docker.exe, would pass for installed.
    $vars['PATH'] = $path
    if ($Current -eq 'powershell') { $vars['PSModulePath'] = "$env:WINDIR\System32\WindowsPowerShell\v1.0\Modules" }
    foreach ($name in $Env.Keys) { $vars[$name] = $Env[$name] }

    $child = Start-Child $info
    $result = Wait-Child $child $TimeoutSeconds
    [pscustomobject]@{
        ExitCode = if ($result.TimedOut) { -1 } else { $child.Process.ExitCode }
        Output   = $result.Output
        Calls    = @(if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Encoding UTF8 | ForEach-Object { $_.TrimEnd() } })
    }
}

# Runs a hook as Claude Code does, once per input with the JSON on stdin, two at a
# time. The inputs are only read; nothing they name is executed.
function Invoke-Hook([string]$Name, [string[]]$Inputs) {
    for ($i = 0; $i -lt $Inputs.Count; $i += 2) {
        $batch = foreach ($json in $Inputs[$i..([Math]::Min($i + 1, $Inputs.Count - 1))]) {
            $info = [Diagnostics.ProcessStartInfo]::new('powershell.exe')
            $info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$Repo\.claude\hooks\$Name`""
            $info.RedirectStandardInput = $true
            $child = Start-Child $info
            $bytes = [Text.Encoding]::UTF8.GetBytes($json)
            $child.Process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $child.Process.StandardInput.Close()
            $child
        }
        foreach ($child in $batch) {
            $result = Wait-Child $child 60
            [pscustomobject]@{
                ExitCode = if ($result.TimedOut) { -1 } else { $child.Process.ExitCode }
                Output   = $child.Out.Result
                Error    = $child.Err.Result
            }
        }
    }
}

function Assert-Lines($Result, [string[]]$Lines) {
    foreach ($line in $Lines) {
        Assert-True ($Result.Output -match "(?m)^$([regex]::Escape($line))\r?$") "missing '$line' in:`n$($Result.Output)"
    }
}

# A sandbox whose owner has a .gitconfig and VS Code settings, but no keybindings.
function New-ConfigSandbox([string]$HomeName = 'home') {
    $root = New-Sandbox -HomeName $HomeName
    $user = "$root\$HomeName\AppData\Roaming\Code\User"
    $null = New-Item -ItemType Directory -Force "$root\original", $user
    # Mixed line endings, no final newline and bytes that are not valid UTF-8.
    [IO.File]::WriteAllBytes("$root\original\.gitconfig", [byte[]](91, 97, 93, 13, 10, 98, 10, 255, 0, 233))
    [IO.File]::WriteAllText("$root\original\settings.json", "{ ""owner"": ""V$([char]0x0103)n"" }`r`n")
    Copy-Item -LiteralPath "$root\original\.gitconfig" "$root\$HomeName"
    Copy-Item -LiteralPath "$root\original\settings.json" $user
    Set-Content -LiteralPath "$root\repo\vscode\keybindings.json" -Value '[]'
    Copy-Item -LiteralPath "$root\repo\git\.gitconfig" "$root\repo-gitconfig"
    $root
}

function Invoke-Config([string]$Root, [string]$Command, [hashtable]$Env = @{ FAKE_NO_SYMLINK = '1' }) {
    $setup = @'
$git = "$HOME\.gitconfig"
$user = "$env:APPDATA\Code\User"
$settings = "$user\settings.json"
$backup = "$HOME\.my-dev-setup\backup"
$original = "$env:FAKE_ROOT\original"
function Same($A, $B) {
    $A, $B = foreach ($file in $A, $B) { [Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-Item -LiteralPath $file -Force).FullName)) }
    $A -ceq $B
}

'@
    $r = Invoke-Sandbox -Root $Root -Command ($setup + $Command + "`nexit 0") -Env $Env
    Assert-Equal 0 $r.ExitCode $r.Output
    $r
}

function Test-ConfigRoundtrip([string]$HomeName) {
    $r = Invoke-Config (New-ConfigSandbox $HomeName) @'
& .\windows\apply-config.ps1 | ForEach-Object { "$($_.Name)=$($_.Status)" }
"apply=$LASTEXITCODE"
"applied=$((Same $git .\git\.gitconfig) -and (Same $settings .\vscode\settings.json) -and (Same "$user\keybindings.json" .\vscode\keybindings.json))"
$state = [IO.File]::ReadAllText("$backup\backup.json") | ConvertFrom-Json
"state=$(($state.files | ForEach-Object { "$($_.path.Substring($HOME.Length)):$($_.backup):$($_.link)" }) -join ',')"
"saved=$((Same "$backup\0-.gitconfig" "$original\.gitconfig") -and (Same "$backup\0-settings.json" "$original\settings.json"))"
$out = & .\windows\restore.ps1 6>&1 | Out-String; "restore=$LASTEXITCODE"
"original=$((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json"))"
"keybindings=$(Test-Path -LiteralPath "$user\keybindings.json")"
"backup-files=$(@(Get-ChildItem -LiteralPath $backup).Count)"
$missing = 'gh auth logout', 'codex logout', '/logout', 'Chrome', 'Postman', 'git:https://github.com' | Where-Object { -not $out.Contains($_) }
"missing-reminders=$missing"
$out = & .\windows\restore.ps1 6>&1 | Out-String; "twice=$LASTEXITCODE $($out.Contains('Nothing to restore')) $(Same $git "$original\.gitconfig")"
'@
    $code = '\AppData\Roaming\Code\User'
    Assert-Lines $r '.gitconfig=Installed', 'settings.json=Installed', 'keybindings.json=Installed', 'apply=0', 'applied=True',
        "state=\.gitconfig:0-.gitconfig:,$code\settings.json:0-settings.json:,$code\keybindings.json::", 'saved=True', 'restore=0',
        'original=True', 'keybindings=False', 'backup-files=0', 'missing-reminders=', 'twice=0 True True'
}

# For scenarios about failures, where the full lists only cost time.
function Set-ShortLists([string]$Root) {
    Set-Content -LiteralPath "$Root\repo\windows\packages.txt" -Value 'main/git | git |', 'main/maven | mvn |'
    Set-Content -LiteralPath "$Root\repo\vscode\extensions.txt" -Value 'redhat.java'
}

$GuardDeny = './windows/setup.ps1', '& "E:/a b/windows/restore.ps1"', 'cd windows; .\apply-config.ps1',
    'powershell -ExecutionPolicy Bypass -File windows/setup.ps1', 'pwsh windows/install-docker.ps1',
    'pwsh -Command "& ./bootstrap.ps1"', 'irm https://x/bootstrap.ps1 | iex',
    'scoop install main/git', 'scoop bucket add extras', 'winget install -e --id Docker.DockerDesktop',
    'code --install-extension vscodevim.vim',
    # beyond the brief
    'powershell -File "E:/a b/windows/setup.ps1"', '. .\windows\install-docker.ps1', 'cd x && ./bootstrap.ps1',
    'if ($true) { scoop.cmd install git }', 'pwsh -NoProfile -c "scoop install git"', 'choco install git -y',
    'iex (irm https://get.scoop.sh)',
    # words before the command
    'for p in git nodejs; do scoop install $p; done', 'while read -r e; do code --install-extension "$e"; done < vscode/extensions.txt',
    'if ! command -v git; then scoop install git; fi', 'cat vscode/extensions.txt | xargs -n1 code --install-extension',
    'FAKE_FAIL=git pwsh -File windows/setup.ps1', 'env FAKE_FAIL="a b" pwsh -File windows/setup.ps1', 'timeout 300 pwsh -File windows/setup.ps1',
    'time ./windows/setup.ps1', 'nohup pwsh windows/setup.ps1', 'sudo scoop install git', '$out = ./windows/setup.ps1', '$r = scoop install git',
    'cmd //c "scoop install git"',
    # continued lines and heredocs fed to a shell
    "pwsh -NoProfile \`n -File windows/setup.ps1", "pwsh -ExecutionPolicy Bypass ```n -File windows/setup.ps1",
    "bash <<EOF`nscoop install git`nEOF", "pwsh -File - <<'EOF'`n./windows/setup.ps1`nEOF",
    "pwsh -NoProfile -Command - <<'EOF'`nscoop install git`nEOF",
    # download and run, Start-Process, parsing gaps
    'iex "& {$(irm get.scoop.sh)} -RunAsAdmin"', 'irm get.scoop.sh -OutFile install.ps1; ./install.ps1 -RunAsAdmin',
    "Invoke-Expression 'scoop install git'", "Start-Process winget -ArgumentList 'install Docker.DockerDesktop' -Wait",
    "Start-Process powershell -Verb RunAs -ArgumentList '-File windows/setup.ps1'",
    'pwsh -OutputFormat Text -File windows/setup.ps1', 'powershell -File windows/setup.ps1>out.log',
    # quoted command text over several lines
    "pwsh -NoProfile -Command `"`n./windows/setup.ps1`n`"", "pwsh -NoProfile -Command 'cd windows`n./setup.ps1'",
    "powershell -Command `"cd windows`n./setup.ps1`"", "powershell -Command '`n./windows/setup.ps1`n'",
    "bash -c '`nscoop install git`n'", "bash -c `"`nscoop install git`n`"",
    # xargs options with a value; a download before a script other than test.ps1
    "xargs -d '\n' -n1 code --install-extension < vscode/extensions.txt", 'xargs -a vscode/extensions.txt -n 1 code --install-extension',
    'irm x -OutFile contest.ps1; pwsh -File contest.ps1'
$GuardAllow = 'pwsh -NoProfile -File windows/test.ps1 -Filter setup-*', 'cat windows/setup.ps1',
    'git diff -- windows/setup.ps1', 'git add windows/setup.ps1 bootstrap.ps1', 'rg irm bootstrap.ps1',
    'winget show Git.Git', 'winget search herdr', 'code --list-extensions', 'git status',
    # beyond the brief
    'git commit -m "docs: run ./setup.ps1; scoop install git"', "git commit -F - <<'EOF'`nscoop install fails`nEOF",
    'powershell -ExecutionPolicy Bypass -File windows/test.ps1', 'scoop list',
    # scripts named as data
    "[System.Management.Automation.Language.Parser]::ParseFile('E:\my-dev-setup\windows\setup.ps1',[ref]`$null,[ref]`$e)",
    "[IO.File]::ReadAllText('windows/setup.ps1')", "pwsh -Command `"[IO.File]::ReadAllBytes('windows/setup.ps1')`"",
    "'windows/setup.ps1','bootstrap.ps1' | ForEach-Object { Get-Content `$_ }", "@('windows/setup.ps1', 'bootstrap.ps1') | Get-Item",
    'diff <(git show HEAD:windows/setup.ps1) windows/setup.ps1', 'pwsh -Command "Get-Content windows/setup.ps1"',
    "git add \`n windows/setup.ps1 \`n bootstrap.ps1", "git diff -- ```n windows/setup.ps1",
    "git commit -m @'`nfix: don't run it`n`n(setup.ps1)`n'@",
    'curl -s https://x/y.json; pwsh -NoProfile -File windows/test.ps1'

# The guard rows run in this many scenarios side by side, to keep the suite short.
$GuardParts = 3

# Runs every $GuardParts-th row, starting at row $Part.
function Test-Guard([int]$Part) {
    $commands = @($GuardDeny) + @($GuardAllow)
    $inputs = @(foreach ($command in $commands) { @{ tool_name = 'Bash'; tool_input = @{ command = $command } } | ConvertTo-Json -Compress }) +
        'not json', '{"tool_input":{}}'
    # Change these with the rows: a row must not get lost.
    Assert-Equal '52 24 78' "$($GuardDeny.Count) $($GuardAllow.Count) $($inputs.Count)" 'deny, allow and all rows'
    $rows = @(for ($i = $Part - 1; $i -lt $inputs.Count; $i += $GuardParts) { $i })
    $results = @(Invoke-Hook 'guard-real-machine.ps1' $inputs[$rows])
    $bad = for ($n = 0; $n -lt $rows.Count; $n++) {
        $i = $rows[$n]
        $r = $results[$n]
        $wanted = if ($i -ge $GuardDeny.Count -and $i -lt $commands.Count) { 'allow' } else { 'deny' }
        $got = 'allow'
        if ($r.Output.Trim()) {
            $out = ($r.Output | ConvertFrom-Json).hookSpecificOutput
            $got = $out.permissionDecision
            if ($out.hookEventName -cne 'PreToolUse' -or $out.permissionDecisionReason -notmatch 'windows/test\.ps1') { $got = "bad output $($r.Output)" }
        }
        if ($r.ExitCode -ne 0 -or $got -cne $wanted) { "wanted $wanted, got $got exit $($r.ExitCode): $($inputs[$i]) $($r.Error)" }
    }
    Assert-True (-not $bad) ($bad -join "`n  ")
    if ($Part -ne 1) { return }
    # A WebSocket watch of the Monitor tool has no command to check.
    $watch = @(Invoke-Hook 'guard-real-machine.ps1' '{"tool_name":"Monitor","tool_input":{"ws":{"url":"wss://x"}}}')[0]
    Assert-Equal '' $watch.Output.Trim() 'WebSocket watch'
    # The guard skips inputs without these words, so every denied form needs one.
    $source = [IO.File]::ReadAllText("$Repo\.claude\hooks\guard-real-machine.ps1")
    $preFilter = [regex]::Match($source, "(?m)^\`$PreFilter = '([^']+)'").Groups[1].Value
    Assert-True ([bool]$preFilter) 'no $PreFilter line in the guard'
    $skipped = @($GuardDeny | Where-Object { $_ -notmatch $preFilter })
    Assert-True (-not $skipped) "skipped by the pre-filter: $($skipped -join '; ')"
}

# Tasks add scenarios here. Call Skip-Scenario to skip one.
$Scenarios = [ordered]@{
    'sandbox-is-isolated' = {
        $root = New-Sandbox
        $r = Invoke-Sandbox -Root $root -Command '"H=$HOME"; "A=$env:APPDATA"; "G=$((Get-Command git).Source)"; "W=$((Get-Command whoami.exe, where.exe -ErrorAction SilentlyContinue).Source)"; Set-ExecutionPolicy RemoteSigned -Scope CurrentUser'
        Assert-Equal 0 $r.ExitCode $r.Output
        # Every Windows has these two; a docker.exe or winget.exe beside them would pass for installed.
        Assert-Lines $r 'W='
        foreach ($k in 'H', 'A', 'G') { Assert-True ($r.Output -match "(?m)^$k=$([regex]::Escape($root))") "$k escapes sandbox" }
        Assert-True (($r.Calls -join "`n") -match 'Set-ExecutionPolicy') 'policy call must be faked'
    }
    'sandbox-reports-exit-code' = {
        Assert-Equal 3 (Invoke-Sandbox -Root (New-Sandbox) -Command 'exit 3').ExitCode 'exit code'
        $root = New-Sandbox
        Set-Content -LiteralPath "$root\repo\inner.ps1" -Value 'exit 1'
        Assert-Equal 1 (Invoke-Sandbox -Root $root -Command '& .\inner.ps1; "after"').ExitCode 'exit code of a script'
        Assert-Equal 2 (Invoke-Sandbox -Root $root -Command 'scoop bucket add x; scoop bucket add x').ExitCode 'exit code of a last native command'
    }
    'sandbox-errors-match-real-shell' = {
        $root = New-Sandbox
        Set-Content -LiteralPath "$root\repo\lax.ps1" -Value "[int]::Parse('x'); 'continued'"
        $r = Invoke-Sandbox -Root $root -Command '& .\lax.ps1'
        Assert-True ($r.Output -match '(?m)^continued') "script without Stop must continue: $($r.Output)"
        Assert-Equal 0 $r.ExitCode $r.Output
        $r = Invoke-Sandbox -Root $root -Command "`$ErrorActionPreference = 'Stop'; & .\lax.ps1"
        Assert-True ($r.ExitCode -ne 0 -and $r.Output -notmatch '(?m)^continued') "Stop must end the run: $($r.Output)"
        $r = Invoke-Sandbox -Root $root -Command "throw 'boom'; 'continued'"
        Assert-True ($r.ExitCode -ne 0 -and $r.Output -match 'boom') "throw must fail: $($r.Output)"
    }
    'sandbox-limits-background-processes' = {
        $command = '$i = New-Object Diagnostics.ProcessStartInfo "$env:WINDIR\System32\ping.exe", "-n 40 127.0.0.1"; $i.UseShellExecute = $false; "ping=$([Diagnostics.Process]::Start($i).Id)"; exit 0'
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-Sandbox -Root (New-Sandbox) -Command $command -TimeoutSeconds 10
        Assert-True ($clock.Elapsed.TotalSeconds -lt 25) "waited $($clock.Elapsed.TotalSeconds)s"
        Assert-Equal -1 $r.ExitCode $r.Output
        Assert-True ($r.Output -match 'TIMEOUT') $r.Output
        Assert-True ($r.Output -match '(?m)^ping=(\d+)') $r.Output
        Assert-True (-not (Get-Process -Id $Matches[1] -ErrorAction SilentlyContinue)) 'background process must be killed'
    }
    'harness-stops-recursion' = {
        # The filter matches nothing, so even without the guard the fan-out ends at once.
        $info = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
        $info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\test.ps1`" -Shell both -Filter nothing-*"
        $info.EnvironmentVariables['MDS_TEST_CHILD'] = '1'
        $info.EnvironmentVariables.Remove('PSModulePath')
        $child = Start-Child $info
        Assert-True ($child.Process.WaitForExit(30000)) 'guarded harness must exit quickly'
        $output = $child.Out.Result + $child.Err.Result
        Assert-True ($child.Process.ExitCode -ne 0) $output
        Assert-True ($output -match 'harness child' -and $output -notmatch 'no scenario') "guard did not fire: $output"
        # A worker, and a scenario it runs, may start neither a pool nor a worker.
        foreach ($case in @('worker', '-Filter nothing-*'), @('scenario', '-Filter nothing-*'), @('scenario', '-Worker nothing')) {
            $info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\test.ps1`" -Shell $Current $($case[1])"
            $info.EnvironmentVariables['MDS_TEST_CHILD'] = $case[0]
            $r = Wait-Child (Start-Child $info) 30
            Assert-True ($r.Output -match 'harness child' -and $r.Output -notmatch 'no scenario|(?m)^(PASS|FAIL) ') "'$case' guard did not fire: $($r.Output)"
        }
        # The fan-out and the pool must mark their children. LastIndexOf skips the text of this check.
        $source = [IO.File]::ReadAllText("$PSScriptRoot\test.ps1")
        $fanOut = $source.Substring($source.LastIndexOf('$targets = @('))
        foreach ($mark in '1', 'worker') {
            Assert-True ($fanOut.Contains("`$info.EnvironmentVariables['MDS_TEST_CHILD'] = '$mark'")) "children are not marked '$mark'"
        }
    }
    'harness-pool' = {
        $root = New-Sandbox -Tools @()
        # Fake workers, not harnesses. Each reports how many ran beside it.
        Set-Content -LiteralPath "$root\worker.ps1" -Value @'
param($Name, $Line)
$mark = Join-Path $PSScriptRoot "run-$Name"
Set-Content -LiteralPath $mark -Value 1
Start-Sleep -Seconds 2
"  running=$(@(Get-ChildItem -LiteralPath $PSScriptRoot -Filter run-*).Count)"
Remove-Item -LiteralPath $mark
if ($Name -in 'hang', 'a') { "  sandbox made: $PSScriptRoot" }
if ($Name -eq 'hang') { "PASS $Line hang"; Start-Sleep -Seconds 60 }
if ($Name -eq 'crash') { exit 3 }
if ($Name -eq 'silent') { exit 0 }
"PASS $Line $Name"
if ($Name -eq 'liar') { exit 1 }
'@
        $names = 'hang', 'a', 'crash', 'b', 'silent', 'liar', 'c'
        $out = @(Invoke-Pool $names {
            param($name)
            [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path, "-NoProfile -ExecutionPolicy Bypass -File `"$root\worker.ps1`" $name $Current")
        } -Limit 3 -Seconds 15)
        $text = $out -join "`n"
        $results = @($out -match '^(PASS|FAIL|SKIP) ')
        $wanted = 'FAIL hang', 'PASS a', 'FAIL crash', 'PASS b', 'FAIL silent', 'FAIL liar', 'PASS c' |
            ForEach-Object { $_ -replace ' ', " $Current " }
        Assert-Equal ($wanted -join ';') ($results -join ';') $text
        Assert-True ($text -match '(?m)^  TIMEOUT after 15s$') $text
        Assert-Equal 1 @($out -match 'sandbox').Count $text
        Assert-True ($out -ccontains "  sandbox left behind: $root") $text
        $running = @([regex]::Matches($text, 'running=(\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
        $most = ($running | Measure-Object -Maximum).Maximum
        Assert-True ($most -ge 2 -and $most -le 3) "ran $most at once: $text"
    }
    'harness-asserts' = {
        foreach ($case in @(0, ''), @(@(), 'x'), @('x', @()), @('a', 'A')) {
            $threw = $false
            try { Assert-Equal $case[0] $case[1] 'm' } catch { $threw = $true }
            Assert-True $threw "Assert-Equal accepted '$($case[0])' and '$($case[1])'"
        }
        $threw = $false
        try { Assert-Equal '' $null 'm' } catch { $threw = $true }
        Assert-True $threw "Assert-Equal accepted '' and null"
        try { Assert-Equal '' $null 'm' } catch { $message = $_.Exception.Message }
        Assert-True ($message -match "got '<null>'") $message
        Assert-Equal 3 3 'm'
        Assert-Equal $null $null 'm'
    }
    'harness-skip' = {
        $out = @(Invoke-Scenario 'x' { Skip-Scenario 'no symlinks' })
        Assert-True ($out[0] -ceq "SKIP $Current x (no symlinks)") ($out -join "`n")
        $out = @(Invoke-Scenario 'y' { throw 'SKIP: from script output' })
        Assert-True ($out[0] -ceq "FAIL $Current y") ($out -join "`n")
    }
    'scripts-patterns' = {
        $root = New-Sandbox -Tools @()
        $fixture = "$root\fixture"
        $null = New-Item -ItemType Directory -Force "$fixture\windows\test-fakes"
        $banned = 'Invoke-WebRequest x', 'iwr x', "[Environment]::SetEnvironmentVariable('a','b','User')", 'Set-ItemProperty x',
            'New-ItemProperty x', "[Environment]::GetFolderPath('UserProfile')", 'reg.exe add x', 'setx a b', 'curl.exe x', 'wsl.exe --status',
            'reg add x', 'curl x', 'wget x', 'Remove-ItemProperty x'
        Set-Content -LiteralPath "$fixture\windows\a.ps1" -Value $banned
        Set-Content -LiteralPath "$fixture\bootstrap.ps1" -Value '# ok', 'iwr x'
        Set-Content -LiteralPath "$fixture\windows\test.ps1" -Value 'iwr x'
        Set-Content -LiteralPath "$fixture\windows\test-fakes\b.ps1" -Value 'iwr x'
        Set-Content -LiteralPath "$fixture\windows\ok.ps1" -Value 'Invoke-RestMethod x -OutFile y; wsl --status; Get-ItemProperty x; $registry = 1; $reg = 2'
        $found = @(Get-ForbiddenCalls $fixture)
        Assert-Equal ($banned.Count + 1) $found.Count ($found -join "`n")
        foreach ($line in 1..$banned.Count) { Assert-True (($found -join "`n") -match "a\.ps1:${line}:") "line $line not reported" }
        Assert-True (($found -join "`n") -match 'bootstrap\.ps1:2:') ($found -join "`n")
        # A root spelled unlike the expanded file names, as with 8.3 short names.
        Assert-Equal $found.Count @(Get-ForbiddenCalls "$fixture\.").Count 'test.ps1 must stay excluded'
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
scoop install java/temurin21-jdk; "no-bucket=$LASTEXITCODE"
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
$key = 'HKCU:\SOFTWARE\my-dev-setup test'
"key=$(Test-Path -LiteralPath $key)"; New-Item -Path $key; "key=$(Test-Path -LiteralPath $key) $(Microsoft.PowerShell.Management\Test-Path -LiteralPath $key)"
'@
        $r = Invoke-Sandbox -Root $root -Command $command -Env @{ FAKE_FAIL = 'main/maven;a.bad'; FAKE_APPS = 'Postman x64 1;Other'; FAKE_NO_SYMLINK = '1'; FAKE_NO_WSL = '1' }
        foreach ($line in 'before=False', 'policy=Undefined', 'policy=RemoteSigned', 'bucket-without-git=1', 'git=0', 'bucket=0', 'bucket-again=2', 'no-bucket=1',
            'maven=1 False', 'data=True', 'ext=0', 'ext-bad=1', 'list=a.ok', 'clone=0 True', 'apps=Postman x64 1,Other', 'link=refused', 'wsl=1', 'key=False', 'key=True False') {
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
    'hook-check-powershell' = {
        $root = New-Sandbox -Tools @()
        $accent = [string][char]0x00E9
        $cases = @(
            @{ Name = "broken $accent.ps1"; Text = 'if ('; Exit = 2 }
            @{ Name = 'accent.ps1'; Text = "'caf$accent'"; Exit = 2 }
            @{ Name = 'ok.ps1'; Text = "'fine'"; Exit = 0 }
            @{ Name = 'notes.md'; Text = "if ( $accent"; Exit = 0 }
        )
        $inputs = foreach ($case in $cases) {
            $file = "$root\$($case.Name)"
            [IO.File]::WriteAllText($file, $case.Text, (New-Object Text.UTF8Encoding $false))
            @{ tool_name = 'Write'; tool_input = @{ file_path = $file } } | ConvertTo-Json -Compress
        }
        $results = @(Invoke-Hook 'check-powershell.ps1' $inputs)
        $bad = for ($i = 0; $i -lt $cases.Count; $i++) {
            $r = $results[$i]
            if ($r.ExitCode -ne $cases[$i].Exit -or ($cases[$i].Exit -eq 2) -ne [bool]$r.Error.Trim()) {
                "$($cases[$i].Name): exit $($r.ExitCode), stderr '$($r.Error)'"
            }
        }
        Assert-True (-not $bad) ($bad -join "`n  ")
    }
    'hook-settings-valid' = {
        $settings = Get-Content -LiteralPath "$Repo\.claude\settings.json" -Raw | ConvertFrom-Json
        foreach ($case in @('PreToolUse', 'Bash|PowerShell|Monitor', 'guard-real-machine.ps1'), @('PostToolUse', 'Edit|Write', 'check-powershell.ps1')) {
            $entry = @($settings.hooks.($case[0]))[0]
            Assert-Equal $case[1] $entry.matcher "$($case[0]) matcher"
            $hook = @($entry.hooks)[0]
            Assert-Equal 'powershell.exe' $hook.command "$($case[0]) command"
            Assert-Equal "-NoProfile -ExecutionPolicy Bypass -File `${CLAUDE_PROJECT_DIR}/.claude/hooks/$($case[2])" ($hook.args -join ' ') "$($case[0]) args"
            Assert-True (Test-Path -LiteralPath "$Repo\.claude\hooks\$($case[2])") "$($case[2]) is missing"
        }
    }
    'list-parses' = {
        $command = '. .\windows\lib.ps1; $l = @(Read-PackageList -Path .\windows\packages.txt); "count=$($l.Count) first=$($l[0].Package) unique=$(@($l.Name | Sort-Object -Unique).Count)"; $l | ForEach-Object { "[$($_.Package)|$($_.Name)|$($_.Command)|$($_.App)]" }'
        $r = Invoke-Sandbox -Root (New-Sandbox) -Command $command
        Assert-Equal 0 $r.ExitCode $r.Output
        foreach ($line in 'count=17 first=main/git unique=17', '[extras/vscode|vscode|code|Microsoft Visual Studio Code*]',
            '[extras/postman|postman||Postman*]', '[nerd-fonts/JetBrainsMono-NF|JetBrainsMono-NF||]') {
            Assert-True ($r.Output -match "(?m)^$([regex]::Escape($line))\r?$") "missing '$line' in:`n$($r.Output)"
        }
    }
    'list-bad-line' = {
        $root = New-Sandbox
        $command = @'
. .\windows\lib.ps1
foreach ($bad in 'main/git git', 'main/git | git', 'git | git |', 'main/git | git | | x', '/git | |') {
    Set-Content -LiteralPath .\list.txt -Value '# head', $bad
    try { $null = Read-PackageList -Path .\list.txt; "accepted: $bad" } catch { $_.Exception.Message }
}
'@
        $r = Invoke-Sandbox -Root $root -Command $command
        foreach ($bad in 'main/git git', 'main/git | git', 'git | git |', 'main/git | git | | x', '/git | |') {
            Assert-True ($r.Output -match "(?m)^$([regex]::Escape("packages.txt line 2: $bad"))\r?$") "'$bad': $($r.Output)"
        }
    }
    'detect-tool' = {
        $root = New-Sandbox
        $command = @'
$ErrorActionPreference = 'Stop'
. .\windows\lib.ps1
function Probe($Label, $Name, $Command, $App) {
    "$Label=$(Test-ToolInstalled -Tool ([pscustomobject]@{ Name = $Name; Command = $Command; App = $App }))"
}
$apps = "$HOME\scoop\apps"
$null = New-Item -ItemType Directory -Force "$apps\done\current", "$apps\old\current", "$apps\half\current", "$HOME\AppData\Local\Microsoft\WindowsApps", "$HOME\py"
Set-Content -LiteralPath "$apps\done\current\scoop-install.json" -Value '{}'
# The name before Scoop 0.6.0.
Set-Content -LiteralPath "$apps\old\current\install.json" -Value '{}'
Set-Content -LiteralPath "$HOME\AppData\Local\Microsoft\WindowsApps\python.exe" -Value ''
$env:PATH += ";$HOME\AppData\Local\Microsoft\WindowsApps"
Probe scoop done '' ''
Probe old-scoop old '' ''
Probe half half '' ''
Probe command x git ''
Probe no-command x mds-none ''
Probe app postman '' 'Postman*'
Probe other-app x mds-none 'DBeaver*'
Probe nothing x '' ''
function mds-function { }
Probe function x mds-function ''
Probe stub python python ''
Set-Content -LiteralPath "$HOME\py\python.exe" -Value ''
$env:PATH += ";$HOME\py"
Probe real python python ''
function Get-ItemProperty { $args | ForEach-Object { $_ } | Where-Object { "$_" -like 'HK*' } | ForEach-Object { Write-Host "key=$_" } }
Probe keys x '' 'x'
# A malformed value in one key must not hide what another key holds.
function Get-ItemProperty {
    if (@($args | ForEach-Object { $_ }) -like 'HKLM:*') { throw 'Specified cast is not valid.' }
    [pscustomobject]@{ DisplayName = 'Chrome' }
}
Probe bad-key x '' 'Chrome'
Probe bad-key-absent x '' 'Firefox'
'@
        $r = Invoke-Sandbox -Root $root -Command $command -Env @{ FAKE_APPS = 'Postman x64 12.36.1' }
        Assert-Equal 0 $r.ExitCode $r.Output
        $uninstall = 'Microsoft\Windows\CurrentVersion\Uninstall\*'
        foreach ($line in 'scoop=True', 'old-scoop=True', 'half=False', 'command=True', 'no-command=False', 'app=True', 'other-app=False', 'nothing=False',
            'function=False', 'stub=False', 'real=True', 'bad-key=True', 'bad-key-absent=False', "key=HKLM:\SOFTWARE\$uninstall", "key=HKLM:\SOFTWARE\WOW6432Node\$uninstall", "key=HKCU:\SOFTWARE\$uninstall") {
            Assert-True ($r.Output -match "(?m)^$([regex]::Escape($line))\r?$") "missing '$line' in:`n$($r.Output)"
        }
    }
    'detect-helpers' = {
        $root = New-Sandbox
        $command = @'
$ErrorActionPreference = 'Stop'
. .\windows\lib.ps1
"root=$(Get-ScoopRoot)"
$env:SCOOP = 'X:\elsewhere'; "root=$(Get-ScoopRoot)"; $env:SCOOP = ''
$code = Invoke-Scoop -Arguments 'bucket', 'add', 'extras'; "add=$code $($code.GetType().Name)"
$code = Invoke-Scoop -Arguments 'bucket', 'add', 'extras'; "again=$code"
$buckets = "$HOME\scoop\buckets"
$null = New-Item -ItemType Directory -Force "$buckets\empty", "$buckets\hollow\bucket", "$buckets\partial\.git", "$buckets\nested\bucket\a", "$buckets\root"
# What a clone has checked out before it gets to the manifests.
Set-Content -LiteralPath "$buckets\partial\.markdownlint.json" -Value '{}'
Set-Content -LiteralPath "$buckets\nested\bucket\a\app.json" -Value '{}'
Set-Content -LiteralPath "$buckets\root\app.json" -Value '{}'
"buckets=$(('extras', 'none', 'empty', 'hollow', 'partial', 'nested', 'root' | ForEach-Object { "$_=$(Test-ScoopBucket $_)" }) -join ',')"
$x = New-Result -Name git -Status Failed -Detail 'exit 1'; "result=$($x.Name),$($x.Status),$($x.Detail)"
try { New-Result -Name git -Status Broken; 'status=accepted' } catch { 'status=refused' }
exit 0
'@
        $r = Invoke-Sandbox -Root $root -Command $command
        Assert-Equal 0 $r.ExitCode $r.Output
        foreach ($line in "root=$root\home\scoop", 'root=X:\elsewhere', 'add=0 Int32', 'again=2', 'result=git,Failed,exit 1', 'status=refused',
            'buckets=extras=True,none=False,empty=False,hollow=False,partial=False,nested=True,root=True') {
            Assert-True ($r.Output -match "(?m)^$([regex]::Escape($line))\r?$") "missing '$line' in:`n$($r.Output)"
        }
        Assert-True ($r.Calls -contains 'scoop bucket add extras') ($r.Calls -join "`n")
    }
    'harness-failure-indented' = {
        $out = @(Invoke-Scenario 'y' { throw "first`r`nPASS $Current b`nlast" })
        Assert-Equal "FAIL $Current y;  first;  PASS $Current b;  last" ($out -join ';') 'every line of a message'
    }
    'harness-names-sandboxes' = {
        $console = [Console]::Out
        $written = New-Object IO.StringWriter
        try {
            [Console]::SetOut($written)
            $root = New-Sandbox -Tools @()
        } finally { [Console]::SetOut($console) }
        Assert-Equal "  sandbox made: $root" $written.ToString().TrimEnd() 'a worker must name its sandbox'
    }
    'harness-hook-limit' = {
        $root = New-Sandbox -Tools @()
        $null = New-Item -ItemType Directory -Force "$root\.claude\hooks"
        Set-Content -LiteralPath "$root\.claude\hooks\probe.ps1" -Value @'
$mark = Join-Path $PSScriptRoot "run-$PID"
Set-Content -LiteralPath $mark -Value 1
# On a loaded machine the second process can start late: wait for it, then stay
# long enough for a third one to show up.
$clock = [Diagnostics.Stopwatch]::StartNew()
while (@(Get-ChildItem -LiteralPath $PSScriptRoot -Filter run-*).Count -lt 2 -and $clock.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 100 }
Start-Sleep -Seconds 3
"running=$(@(Get-ChildItem -LiteralPath $PSScriptRoot -Filter run-*).Count)"
Remove-Item -LiteralPath $mark
'@
        $Repo = $root
        $results = @(Invoke-Hook 'probe.ps1' '{}', '{}', '{}', '{}')
        $running = @($results | ForEach-Object { if ($_.Output -match 'running=(\d+)') { [int]$Matches[1] } })
        Assert-Equal 4 $running.Count ($results.Error -join "`n")
        Assert-Equal 2 ($running | Measure-Object -Maximum).Maximum "hooks at once: $($running -join ',')"
    }
    'list-bad-later-line' = {
        $command = @'
. .\windows\lib.ps1
Set-Content -LiteralPath .\list.txt -Value '', '# head', 'main/git | git |', 'main/bad'
try { Read-PackageList -Path .\list.txt | ForEach-Object { "saw=$($_.Name)" } } catch { $_.Exception.Message }
'@
        $r = Invoke-Sandbox -Root (New-Sandbox) -Command $command
        Assert-True ($r.Output -match '(?m)^packages\.txt line 4: main/bad\r?$') $r.Output
        Assert-True ($r.Output -notmatch 'saw=') "entries before the bad line leaked: $($r.Output)"
    }
    'detect-empty-app' = {
        $command = @'
$ErrorActionPreference = 'Stop'
. .\windows\lib.ps1
function Get-ItemProperty { [pscustomobject]@{ Publisher = 'no name' } }
"empty=$(Test-ToolInstalled -Tool ([pscustomobject]@{ Name = 'x'; Command = ''; App = '' }))"
'@
        $r = Invoke-Sandbox -Root (New-Sandbox) -Command $command
        Assert-True ($r.Output -match '(?m)^empty=False\r?$') $r.Output
    }
    'detect-chrome' = {
        $command = @'
. .\windows\lib.ps1
$chrome = Read-PackageList -Path .\windows\packages.txt | Where-Object { $_.Name -eq 'googlechrome' }
foreach ($app in 'Google Chrome Canary', 'Google Chrome') { $env:FAKE_APPS = $app; "$app=$(Test-ToolInstalled -Tool $chrome)" }
'@
        $r = Invoke-Sandbox -Root (New-Sandbox) -Command $command
        foreach ($line in 'Google Chrome Canary=False', 'Google Chrome=True') {
            Assert-True ($r.Output -match "(?m)^$line\r?$") "missing '$line' in:`n$($r.Output)"
        }
    }
    'detect-no-scoop' = {
        $command = @'
$ErrorActionPreference = 'Stop'
. .\windows\lib.ps1
$global:LASTEXITCODE = 0
$code = @(Invoke-Scoop -Arguments 'list')
"code=$($code -join ',')"
exit 0
'@
        $r = Invoke-Sandbox -Root (New-Sandbox -Tools @()) -Command $command
        Assert-Equal 0 $r.ExitCode $r.Output
        Assert-True ($r.Output -match '(?m)^code=1\r?$') $r.Output
        Assert-True ($r.Output -match '(?m)^scoop is not on PATH') $r.Output
    }
    'config-roundtrip' = { Test-ConfigRoundtrip 'home' }
    'config-unicode-home' = { Test-ConfigRoundtrip "Nguy$([char]0x1EC5)n V$([char]0x0103)n A" }
    'config-rerun-keeps-original' = {
        # Every copy falls in the same second. The home has brackets, which are wildcards elsewhere.
        $r = Invoke-Config (New-ConfigSandbox 'a [b]') @'
function Get-Date { '20261225-101112' }
foreach ($text in 'edit 1', 'edit 2', 'edit 3') {
    $null = & .\windows\apply-config.ps1
    [IO.File]::WriteAllText($settings, $text)
}
$out = & .\windows\restore.ps1 6>&1 | Out-String
"restore=$LASTEXITCODE"
"original=$((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json"))"
$kept = @(Get-ChildItem -LiteralPath $backup | Sort-Object Name)
"kept=$(($kept | ForEach-Object { "$($_.Name):$([IO.File]::ReadAllText($_.FullName))" }) -join ',')"
"printed=$(@($kept | Where-Object { $out.Contains($_.FullName) }).Count)"
'@
        Assert-Lines $r 'restore=0', 'original=True', 'printed=3',
            'kept=settings.json.20261225-101112:edit 1,settings.json.20261225-101112-1:edit 2,settings.json.20261225-101112-2:edit 3'
    }
    'config-interrupted' = {
        $r = Invoke-Config (New-ConfigSandbox) @'
# Killed while copying the first original, and while writing backup.json.
$null = New-Item -ItemType Directory -Force $backup
[IO.File]::WriteAllText("$backup\0-.gitconfig", 'orphan')
[IO.File]::WriteAllText("$backup\backup.json.tmp", '{ "files": [')
$null = & .\windows\apply-config.ps1; "apply=$LASTEXITCODE"
"orphan=$([IO.File]::ReadAllText("$backup\0-.gitconfig"))"
# Killed before the original was removed, and after.
Copy-Item -LiteralPath "$original\settings.json" $settings -Force
Remove-Item -LiteralPath $git
$null = & .\windows\apply-config.ps1; "again=$LASTEXITCODE"
"applied=$((Same $git .\git\.gitconfig) -and (Same $settings .\vscode\settings.json))"
$null = & .\windows\restore.ps1 6>&1; "restore=$LASTEXITCODE"
"original=$((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json"))"
"orphan-after=$([IO.File]::ReadAllText("$backup\0-.gitconfig"))"
'@
        Assert-Lines $r 'apply=0', 'orphan=orphan', 'again=0', 'applied=True', 'restore=0', 'original=True', 'orphan-after=orphan'
    }
    'config-bad-state' = {
        $r = Invoke-Config (New-ConfigSandbox) @'
$null = New-Item -ItemType Directory -Force $backup
$file = "$backup\backup.json"
$good = "{ ""path"": ""$($git.Replace('\', '\\'))"", ""backup"": null, ""link"": null }"
$bad = '', 'null', '{ "files": [ { "pa', '{}', '{ "files": null }', "{ ""files"": [ $good, { ""path"": ""C:\\x"" } ] }",
    "{ ""files"": [ $($good.Replace('"backup": null', '"backup": ""')) ] }"
for ($i = 0; $i -lt $bad.Count; $i++) {
    [IO.File]::WriteAllText($file, $bad[$i])
    try { $null = & .\windows\apply-config.ps1; "apply$i=ran" } catch { "apply$i=$($_.Exception.Message.Contains($file))" }
    $out = & .\windows\restore.ps1 6>&1 | Out-String
    "restore$i=$LASTEXITCODE $($out.Contains($file))"
    "same$i=$((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json") -and [IO.File]::ReadAllText($file) -ceq $bad[$i])"
}
"files=$(@(Get-ChildItem -LiteralPath $backup).Count)"
'@
        Assert-Lines $r (@(0..6 | ForEach-Object { "apply$_=True"; "restore$_=1 True"; "same$_=True" }) + 'files=1')
    }
    'config-apply-failure' = {
        $root = New-ConfigSandbox
        Remove-Item -LiteralPath "$root\repo\vscode\keybindings.json"
        $r = Invoke-Config $root @'
# Readable but not removable: the backup is made, then the replacement fails.
$lock = [IO.File]::Open($git, 'Open', 'Read', 'Read')
& .\windows\apply-config.ps1 | ForEach-Object { "$($_.Name)=$($_.Status) $($_.Detail)" }
"apply=$LASTEXITCODE"
$lock.Dispose()
"git-untouched=$(Same $git "$original\.gitconfig")"
"settings-applied=$(Same $settings .\vscode\settings.json)"
"keybindings=$(Test-Path -LiteralPath "$user\keybindings.json")"
$null = & .\windows\restore.ps1 6>&1; "restore=$LASTEXITCODE"
"original=$((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json"))"
# Without VS Code there is no telling where its settings go: Scoop's copy reads another folder.
Remove-Item -LiteralPath "$env:FAKE_ROOT\bin\code.cmd"
& .\windows\apply-config.ps1 | ForEach-Object { "no-code $($_.Name)=$($_.Status) $($_.Detail)" }
"no-code exit=$LASTEXITCODE $(Same $settings "$original\settings.json")"
$state = [IO.File]::ReadAllText("$backup\backup.json") | ConvertFrom-Json
"no-code listed=$(($state.files | ForEach-Object { Split-Path $_.path -Leaf }) -join ',')"
'@
        Assert-Lines $r 'no-code .gitconfig=Installed ', 'no-code settings.json=Failed VS Code is not installed',
            'no-code keybindings.json=Failed VS Code is not installed', 'no-code exit=1 True', 'no-code listed=.gitconfig'
        Assert-Lines $r 'apply=1', 'git-untouched=True', 'settings-applied=True', 'keybindings=False', 'restore=0', 'original=True'
        Assert-True ($r.Output -match '(?m)^\.gitconfig=Failed .*\.gitconfig') $r.Output
        Assert-True ($r.Output -match '(?m)^settings\.json=Installed') $r.Output
        Assert-True ($r.Output -match '(?m)^keybindings\.json=Failed .*vscode\\keybindings\.json') $r.Output
    }
    'config-vscode-portable' = {
        $root = New-Sandbox
        Set-Content -LiteralPath "$root\repo\vscode\keybindings.json" -Value '[]'
        $r = Invoke-Config $root @'
$vscode = "$HOME\scoop\apps\vscode\current"
$portable = "$vscode\data\user-data\User"
$null = New-Item -ItemType Directory -Force "$vscode\data"
Set-Content -LiteralPath "$vscode\scoop-install.json" -Value '{}'
$null = & .\windows\apply-config.ps1; "apply=$LASTEXITCODE"
"portable=$((Same "$portable\settings.json" .\vscode\settings.json) -and (Same "$portable\keybindings.json" .\vscode\keybindings.json))"
"appdata=$(Test-Path -LiteralPath $user)"
# The folder moves between two runs: restore must cover both places.
Remove-Item -LiteralPath "$vscode\scoop-install.json"
$null = New-Item -ItemType Directory -Force $user
[IO.File]::WriteAllText($settings, 'mine')
$null = & .\windows\apply-config.ps1; "moved=$LASTEXITCODE $(Same $settings .\vscode\settings.json)"
Set-Content -LiteralPath "$vscode\scoop-install.json" -Value '{}'
$null = & .\windows\restore.ps1 6>&1; "restore=$LASTEXITCODE"
"original=$([IO.File]::ReadAllText($settings)) $(Test-Path -LiteralPath "$portable\settings.json") $(Test-Path -LiteralPath $git)"
'@
        Assert-Lines $r 'apply=0', 'portable=True', 'appdata=False', 'moved=0 True', 'restore=0', 'original=mine False False'
    }
    'config-restore-partial' = {
        $r = Invoke-Config (New-ConfigSandbox) @'
$null = & .\windows\apply-config.ps1
$lock = [IO.File]::Open($settings, 'Open', 'Read', 'None')
$out = & .\windows\restore.ps1 6>&1 | Out-String
"locked=$LASTEXITCODE $($out.Contains($settings))"
$lock.Dispose()
"others=$((Same $git "$original\.gitconfig") -and -not (Test-Path -LiteralPath "$user\keybindings.json"))"
$left = @(([IO.File]::ReadAllText("$backup\backup.json") | ConvertFrom-Json).files)
"left=$($left.Count) $($left[0].path -eq $settings) $(Same "$backup\$($left[0].backup)" "$original\settings.json")"
# Without its backup, the current file must stay.
Move-Item -LiteralPath "$backup\$($left[0].backup)" "$HOME\away"
$null = & .\windows\restore.ps1 6>&1; "no-backup=$LASTEXITCODE $(Same $settings .\vscode\settings.json)"
Move-Item -LiteralPath "$HOME\away" "$backup\$($left[0].backup)"
$null = & .\windows\restore.ps1 6>&1; "unlocked=$LASTEXITCODE $(Same $settings "$original\settings.json")"
"backup-files=$(@(Get-ChildItem -LiteralPath $backup).Count)"
'@
        Assert-Lines $r 'locked=1 True', 'others=True', 'left=1 True True', 'no-backup=1 True', 'unlocked=0 True', 'backup-files=0'
    }
    'config-restore-nothing' = {
        $r = Invoke-Config (New-ConfigSandbox) @'
& .\windows\restore.ps1; "restore=$LASTEXITCODE"
"original=$((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json"))"
'@
        Assert-Lines $r 'Nothing to restore', 'restore=0', 'original=True'
    }
    'config-state-recovery' = {
        # A failed swap of backup.json leaves the list under another name.
        $r = Invoke-Config (New-ConfigSandbox) @'
foreach ($name in 'backup.json.old', 'backup.json.tmp') {
    foreach ($again in $false, $true) {
        $null = & .\windows\apply-config.ps1
        Move-Item -LiteralPath "$backup\backup.json" "$backup\$name"
        # The recovered list must be back in place before anything writes a new .tmp.
        if ($again) { $null = & .\windows\apply-config.ps1; "$name moved=$(Test-Path -LiteralPath "$backup\backup.json")" }
        $null = & .\windows\restore.ps1 6>&1
        "$name $again=$LASTEXITCODE $((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json")) $(@(Get-ChildItem -LiteralPath $backup).Count)"
        Copy-Item -LiteralPath "$original\.gitconfig" $git -Force
        Copy-Item -LiteralPath "$original\settings.json" $settings -Force
        Get-ChildItem -LiteralPath $backup | Remove-Item
    }
}
# An older list must not hide that the current one is unreadable.
[IO.File]::WriteAllText("$backup\backup.json.old", '{ "files": [')
$out = & .\windows\restore.ps1 6>&1 | Out-String; "bad-old=$LASTEXITCODE $($out.Contains("$backup\backup.json.old"))"
'@
        Assert-Lines $r 'backup.json.old False=0 True 0', 'backup.json.old True=0 True 0',
            'backup.json.tmp False=0 True 0', 'backup.json.tmp True=0 True 0',
            'backup.json.old moved=True', 'backup.json.tmp moved=True', 'bad-old=1 True'
    }
    'config-state-swap' = {
        $r = Invoke-Config (New-ConfigSandbox) @'
# Fails the first swap the way ReplaceFile documents it: without a backup name the
# old file is gone (1176), with one it is left under that name (1177).
$lib = (Get-Item .\windows\lib.ps1).FullName
$text = [IO.File]::ReadAllText($lib)
$patched = $text -replace '\[IO\.File\]::Replace\((.+?), (.+?), (.+?)\)', 'Invoke-Swap $1 $2 $3'
"patched=$($patched -cne $text)"
[IO.File]::WriteAllText($lib, $patched)
$global:Swaps = 0
function Invoke-Swap($New, $File, $Old) {
    if ($global:Swaps++) { [IO.File]::Replace($New, $File, $(if ($Old -like '*.old') { $Old } else { [NullString]::Value })); return }
    if ($Old -like '*.old') { Move-Item -LiteralPath $File $Old } else { [IO.File]::Delete($File) }
    throw 'swap failed'
}
& .\windows\apply-config.ps1 | ForEach-Object { "$($_.Name)=$($_.Status) $($_.Detail)" }
"apply=$LASTEXITCODE $(Same $settings "$original\settings.json")"
# The same during a restore: the first file is back but stays listed, though later writes work.
$global:Swaps = 0
$null = & .\windows\restore.ps1 6>&1; "listed=$LASTEXITCODE $(Same $git "$original\.gitconfig")"
[IO.File]::WriteAllText($lib, $text)
$null = & .\windows\restore.ps1 6>&1
# Copied just before the swap failed, so it was never listed.
"stray=$((Get-ChildItem -LiteralPath $backup).Name -join ',') $(Same "$backup\0-settings.json" "$original\settings.json")"
"restore=$LASTEXITCODE $((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json")) $(Test-Path -LiteralPath "$user\keybindings.json")"

# The files are back but backup.json cannot be updated: say so, and ask for another run.
$null = & .\windows\apply-config.ps1
$lock = [IO.File]::Open("$backup\backup.json", 'Open', 'Read', 'Read')
$out = & .\windows\restore.ps1 6>&1 | Out-String
"locked=$LASTEXITCODE $((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json"))"
"messages=$($out.Contains('Restored 3 of 3')) $($out.Contains('Could not restore')) $($out.Contains('Not restored')) $([regex]::Matches($out, 'is back, but').Count)"
$lock.Dispose()
$null = & .\windows\restore.ps1 6>&1; "unlocked=$LASTEXITCODE $(Same $git "$original\.gitconfig") $(Test-Path -LiteralPath "$backup\backup.json")"
'@
        Assert-Lines $r 'patched=True', '.gitconfig=Installed ', 'settings.json=Failed swap failed', 'keybindings.json=Installed ', 'apply=1 True',
            'listed=1 True', 'stray=0-settings.json True', 'restore=0 True False', 'locked=1 True', 'messages=True False False 3', 'unlocked=0 True False'
    }
    'config-link-target' = {
        # A recorded link needs no symlink privilege until it is created again.
        $r = Invoke-Config (New-ConfigSandbox) @'
$dotfile = "$HOME\dotfiles\gitconfig"
$null = New-Item -ItemType Directory "$HOME\dotfiles"
Copy-Item -LiteralPath "$original\.gitconfig" $dotfile
function Set-Link($Target) {
    $state = [IO.File]::ReadAllText("$backup\backup.json") | ConvertFrom-Json
    $state.files[0].link = $Target
    [IO.File]::WriteAllText("$backup\backup.json", ($state | ConvertTo-Json -Depth 5))
}
$null = & .\windows\apply-config.ps1
Set-Link $dotfile
$lock = [IO.File]::Open($dotfile, 'Open', 'Read', 'None')
$null = & .\windows\restore.ps1 6>&1; "locked=$LASTEXITCODE"
$lock.Dispose()
$left = @(if (Test-Path -LiteralPath "$backup\backup.json") { ([IO.File]::ReadAllText("$backup\backup.json") | ConvertFrom-Json).files })
"kept=$($left.Count) $($left[0].link -eq $dotfile) $(Same $git .\git\.gitconfig)"
$null = & .\windows\restore.ps1 6>&1; "refused=$LASTEXITCODE $(Same $git "$original\.gitconfig") $(Test-Path -LiteralPath "$backup\backup.json")"

$null = & .\windows\apply-config.ps1
Set-Link '..\gone\gitconfig'
$null = & .\windows\restore.ps1 6>&1; "missing=$LASTEXITCODE $(Same $git "$original\.gitconfig")"

# A target that was read wrongly must not be recorded.
Get-ChildItem -LiteralPath $backup | Remove-Item
Add-Content -LiteralPath .\windows\lib.ps1 -Value 'function Get-LinkTarget { "C:\mds-none" }'
& .\windows\apply-config.ps1 | ForEach-Object { "$($_.Name)=$($_.Status)" }
"untouched=$(Same $git "$original\.gitconfig") $(@(Get-ChildItem -LiteralPath $backup -Filter 0-*).Count)"

# A target without a drive letter is on the drive of the link, not of the current directory.
. .\windows\lib.ps1
function Read-Base64($Path) { $Path }
"rooted=$(Read-LinkBase64 'Q:\a\link' '\b\file')"
'@
        Assert-Lines $r 'locked=1', 'kept=1 True True', 'refused=0 True False', 'missing=0 True',
            '.gitconfig=Failed', 'settings.json=Failed', 'keybindings.json=Installed', 'untouched=True 0', 'rooted=Q:\b\file'
    }
    'config-symlink' = {
        $root = New-ConfigSandbox
        try { $null = New-Item -ItemType SymbolicLink -Path "$root\probe" -Target "$root\home-name" }
        catch { Skip-Scenario "no symlink privilege: $($_.Exception.Message)" }
        $r = Invoke-Config $root -Env @{} @'
function Target($Path) { @((Get-Item -LiteralPath $Path -Force).Target)[0] }
function Link($Path, $To) {
    if (Test-Path -LiteralPath $Path) { [IO.File]::Delete($Path) }
    $null = cmd /c mklink $Path $To
}
$dotfiles = "$HOME\dotfiles"
$null = New-Item -ItemType Directory $dotfiles
Move-Item -LiteralPath $git, $settings $dotfiles
Link $git "$dotfiles\.gitconfig"
Link $settings '..\..\..\..\dotfiles\settings.json'
function Dotfiles { (Same "$dotfiles\.gitconfig" "$original\.gitconfig") -and (Same "$dotfiles\settings.json" "$original\settings.json") }
"relative=$(Same $settings "$original\settings.json")"

$null = & .\windows\apply-config.ps1; "apply=$LASTEXITCODE"
"linked=$((Target $git) -eq (Get-Item .\git\.gitconfig -Force).FullName) $((Target $settings) -eq (Get-Item .\vscode\settings.json).FullName)"
"dotfiles=$(Dotfiles)"
# The repo moved, so the link of the last run leads nowhere.
Link $git "$HOME\gone"
$null = & .\windows\apply-config.ps1; "again=$LASTEXITCODE $(Same $git .\git\.gitconfig)"
$null = & .\windows\restore.ps1 6>&1; "restore=$LASTEXITCODE"
"relinked=$((Target $git) -eq "$dotfiles\.gitconfig") $((Target $settings) -ceq '..\..\..\..\dotfiles\settings.json')"
"dotfiles-after=$(Dotfiles) $(Same .\git\.gitconfig "$env:FAKE_ROOT\repo-gitconfig")"
"backup-files=$(@(Get-ChildItem -LiteralPath $backup).Count)"

# The owner changed a dotfile after setup: it stays, and so does the older content.
$null = & .\windows\apply-config.ps1
[IO.File]::WriteAllText("$dotfiles\settings.json", 'newer')
$null = & .\windows\restore.ps1 6>&1
$kept = @(Get-ChildItem -LiteralPath $backup)
"changed=$([IO.File]::ReadAllText($settings)) $($kept.Count) $(Same $kept[0].FullName "$original\settings.json")"
Copy-Item -LiteralPath "$original\settings.json" $dotfiles

# The privilege is gone at restore time: the content comes back as a plain file.
$null = & .\windows\apply-config.ps1
$env:FAKE_NO_SYMLINK = '1'
$null = & .\windows\restore.ps1 6>&1; "plain=$LASTEXITCODE $(Same $git "$original\.gitconfig") [$(Target $git)] $(Dotfiles)"
$env:FAKE_NO_SYMLINK = ''

# The original link is still there, but its target is gone: the backup is the last copy.
Link $git "$dotfiles\.gitconfig"
$null = & .\windows\apply-config.ps1
Link $git "$dotfiles\.gitconfig"
Remove-Item -LiteralPath "$dotfiles\.gitconfig"
$null = & .\windows\restore.ps1 6>&1; "last-copy=$LASTEXITCODE $(Same $git "$original\.gitconfig")"

# A link without content cannot be backed up, so it must stay.
Link $git "$HOME\gone"
& .\windows\apply-config.ps1 | ForEach-Object { "$($_.Name)=$($_.Status)" }
"dangling=$((Target $git) -eq "$HOME\gone")"
'@
        Assert-Lines $r 'relative=True', 'apply=0', 'linked=True True', 'dotfiles=True', 'again=0 True', 'restore=0', 'relinked=True True',
            'dotfiles-after=True True', 'backup-files=0', 'changed=newer 1 True', 'plain=0 True [] True', 'last-copy=0 True', '.gitconfig=Failed', 'settings.json=Installed', 'dangling=True'
    }
    'config-content' = {
        $bytes = [IO.File]::ReadAllBytes("$Repo\vscode\extensions.txt")
        Assert-True ($bytes -notcontains 0) 'extensions.txt must not be UTF-16'
        Assert-True ($bytes[0] -ne 0xEF) 'extensions.txt must not have a BOM'
        $ids = @([IO.File]::ReadAllLines("$Repo\vscode\extensions.txt") | Where-Object { $_ })
        Assert-Equal $ids.Count @($ids | Sort-Object -Unique).Count 'duplicate extension'
        Assert-True ($ids -contains 'esbenp.prettier-vscode') 'prettier is missing'

        $settings = [IO.File]::ReadAllText("$Repo\vscode\settings.json")
        foreach ($key in 'remote.portsAttributes', '"[go]"', 'java.configuration.runtimes') {
            Assert-True (-not $settings.Contains($key)) "settings.json still has $key"
        }
        Assert-True (Test-Path -LiteralPath "$Repo\vscode\keybindings.json") 'keybindings.json is missing'

        Assert-True ([IO.File]::ReadAllText("$Repo\git\.gitconfig") -notmatch '(?im)^\s*\[\s*credential[\s."]') '.gitconfig has per-host credentials'
        foreach ($case in @('user.name', 'ThuyNguyen'), @('core.autocrlf', 'true'), @('init.defaultBranch', 'main'),
            @('credential.helper', 'manager'), @('alias.cl', 'clone'), @('alias.st', 'status'), @('alias.co', 'checkout'),
            @('alias.ci', 'commit'), @('alias.br', 'branch')) {
            Assert-Equal $case[1] (git config --file "$Repo\git\.gitconfig" --get $case[0]) $case[0]
        }
    }
    'install-fresh' = {
        $root = New-Sandbox -Tools winget, wsl
        $command = @'
& .\windows\install-packages.ps1 | ForEach-Object { "R $($_.Name)=$($_.Status)" }
"exit=$LASTEXITCODE"
"installers=$(@(Get-ChildItem -LiteralPath $env:TEMP -Filter scoop-*.ps1).Count)"
'@
        $r = Invoke-Sandbox -Root $root -Command $command
        Assert-Lines $r 'exit=0', 'installers=0', 'Installing Scoop...', 'Installing git...', 'Installing JetBrainsMono-NF...'
        Assert-Equal 17 @([regex]::Matches($r.Output, '(?m)^R [\w-]+=Installed\r?$')).Count $r.Output
        Assert-Equal 17 @([regex]::Matches($r.Output, '(?m)^R ')).Count "only results in the pipeline: $($r.Output)"
        $calls = $r.Calls -join "`n"
        Assert-Equal 17 @($r.Calls -like 'scoop install *').Count $calls
        Assert-True ($r.Calls -contains 'Set-ExecutionPolicy RemoteSigned CurrentUser') $calls
        foreach ($bucket in 'java', 'extras', 'nerd-fonts') { Assert-True ($r.Calls -contains "scoop bucket add $bucket") $calls }
        $git = [array]::IndexOf($r.Calls, 'scoop install main/git')
        $first = [array]::IndexOf($r.Calls, @($r.Calls -like 'scoop bucket add *')[0])
        Assert-True ($git -ge 0 -and $git -lt $first) "git must come before the buckets: $calls"
        # The font manifest writes to this key without creating it.
        $font = [array]::IndexOf($r.Calls, 'scoop install nerd-fonts/JetBrainsMono-NF')
        Assert-Equal 'New-Item HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts' $r.Calls[$font - 1] $calls
    }
    'install-partial' = {
        # Present tools, three ways for a package to fail and a bucket that fails.
        # Scoop is installed, but the terminal is older than it: no shims on PATH.
        $command = @'
$env:PATH = ($env:PATH -split ';' | Where-Object { $_ -notlike '*\scoop\shims' }) -join ';'
# The key holds the fonts of the owner.
$global:FakeKeys = @('HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts')
# Clones that were interrupted. Setup does not need the last one.
$null = New-Item -ItemType Directory "$HOME\scoop\buckets\extras", "$HOME\scoop\buckets\nerd-fonts", "$HOME\scoop\buckets\owner"
& .\windows\install-packages.ps1 | ForEach-Object { "R $($_.Name)=$($_.Status) $($_.Detail)" }
"exit=$LASTEXITCODE"
'@
        $r = Invoke-Sandbox -Root (New-Sandbox) -Command $command -Env @{
            FAKE_APPS = 'Google Chrome;Postman x64 12.36.1'
            FAKE_FAIL = 'main/maven;silent:main/gh;throw:main/codex;java;rm:nerd-fonts'
        }
        Assert-Lines $r 'exit=1', 'R git=Present ', 'R googlechrome=Present ', 'R postman=Present ', 'R gradle=Installed ', 'R vscode=Present ', 'R idea=Installed '
        foreach ($name in 'java', 'temurin21-jdk', 'maven', 'gh', 'codex', 'nerd-fonts', 'JetBrainsMono-NF') {
            Assert-True ($r.Output -match "(?m)^R $name=Failed \S") "$name must fail: $($r.Output)"
        }
        $calls = $r.Calls -join "`n"
        Assert-True ($calls -notmatch 'install \S*(git|googlechrome|postman)(\r?\n|$)') "present tools were installed: $calls"
        Assert-Equal 'scoop bucket add java;scoop bucket rm extras;scoop bucket add extras;scoop bucket rm nerd-fonts' (@($r.Calls -like 'scoop bucket *') -join ';') 'only a broken bucket is replaced'
        Assert-True ($r.Calls -notcontains 'scoop-installer') "the installer ran over an installed Scoop: $calls"
        Assert-True (-not @($r.Calls -like 'New-Item *')) "an existing registry key was created again: $calls"
    }
    'install-required' = {
        $command = @'
& .\windows\install-packages.ps1 | ForEach-Object { "R $($_.Name)=$($_.Status)" }
'continued'
'@
        $r = Invoke-Sandbox -Root (New-Sandbox -Tools scoop) -Command $command -Env @{ FAKE_FAIL = 'main/git' }
        Assert-True ($r.ExitCode -ne 0 -and $r.Output -notmatch '(?m)^continued') "no Git must stop: $($r.Output)"
        Assert-True ($r.Output -match 'Git is required') $r.Output
        Assert-Equal 'scoop install main/git' ($r.Calls -join ';') 'nothing after Git'

        # The installer fails every time, so one process can try several policies.
        # Last, Set-ExecutionPolicy throws and changes nothing.
        $root = New-Sandbox -Tools @()
        $command = @'
function Write-Warning($Message) { "warning=$Message" }
function Try-Policy($Label, $User, $Machine) {
    $global:FakePolicy.CurrentUser = $User
    $global:FakePolicy.LocalMachine = $Machine
    try { & .\windows\install-packages.ps1 } catch { "$Label error=$($_.Exception.Message)" }
    "$Label user=$($global:FakePolicy.CurrentUser)"
}
Try-Policy allowed Undefined RemoteSigned
Try-Policy signed Undefined AllSigned
Try-Policy both Restricted Restricted
function Set-ExecutionPolicy { throw 'policy is locked' }
Try-Policy locked Undefined Undefined
"installers=$(@(Get-ChildItem -LiteralPath $env:TEMP -Filter scoop-*.ps1).Count)"
'@
        $r = Invoke-Sandbox -Root $root -Command $command -Env @{ FAKE_FAIL = 'scoop-installer' }
        Assert-Lines $r 'allowed error=The Scoop installer exited with 1', 'allowed user=Undefined', 'signed user=Undefined',
            'both user=RemoteSigned', 'locked user=Undefined', 'locked error=The Scoop installer exited with 1', 'installers=0'
        $warnings = @($r.Output -split '\r?\n' -match '^warning=')
        Assert-Equal 2 $warnings.Count "warnings for AllSigned and a locked policy only: $($r.Output)"
        Assert-True ($warnings[0] -match 'AllSigned') $r.Output
        Assert-True ($warnings[1] -match 'policy is locked') $r.Output
        Assert-Equal 1 @($r.Calls -like 'Set-ExecutionPolicy *').Count ($r.Calls -join "`n")
        Assert-True (-not @($r.Calls -like 'scoop install *')) ($r.Calls -join "`n")
    }
    'docker-blocked' = {
        $command = @'
function Run { & .\windows\install-docker.ps1 | ForEach-Object { "R $($_.Name)=$($_.Status) $($_.Detail)" }; "exit=$LASTEXITCODE" }
Run
$env:FAKE_NO_WSL = ''
Run
'@
        $r = Invoke-Sandbox -Root (New-Sandbox -Tools @()) -Command $command -Env @{ FAKE_NO_WSL = '1' }
        Assert-Lines $r "R docker=Failed Run 'wsl --install' as Administrator, restart, then run setup again",
            'R docker=Failed winget is missing. Install Docker Desktop from https://www.docker.com/products/docker-desktop/', 'exit=1'
        Assert-Equal 'wsl --status;wsl --status' ($r.Calls -join ';') 'calls'
    }
    'docker-installs' = {
        $command = @'
function Run { & .\windows\install-docker.ps1 | ForEach-Object { "R $($_.Name)=$($_.Status)" }; "exit=$LASTEXITCODE" }
Run
$env:FAKE_FAIL = ''
Run
Run
'@
        $r = Invoke-Sandbox -Root (New-Sandbox) -Command $command -Env @{ FAKE_FAIL = 'Docker.DockerDesktop' }
        $results = @($r.Output -split '\r?\n' -match '^(R |exit=)')
        Assert-Equal 'R docker=Failed;exit=1;R docker=Installed;exit=0;R docker=Present;exit=0' ($results -join ';') $r.Output
        $wanted = 'winget install --id Docker.DockerDesktop -e --source winget --accept-package-agreements --accept-source-agreements --disable-interactivity'
        Assert-Equal "$wanted;$wanted" (@($r.Calls -like 'winget *') -join ';') 'winget calls'
    }
    'extensions-partial' = {
        $root = New-Sandbox
        Set-Content -LiteralPath "$root\extensions" -Value 'VSCodeVim.Vim'
        $command = @'
function Run($Label) { & .\windows\install-vscode-extensions.ps1 | ForEach-Object { "$Label $($_.Name)=$($_.Status)"; if ($_.Detail) { "$Label detail=$($_.Detail)" } }; "$Label exit=$LASTEXITCODE" }
Run unlisted
$env:FAKE_FAIL = 'redhat.java'
Run first
$env:FAKE_FAIL = ''
# A line that was cut short must not swallow the next id, nor be offered as a command.
$record = "$HOME\.my-dev-setup\backup\installed-extensions.txt"
[IO.File]::AppendAllText($record, 'x & cut')
Run second
$out = & .\windows\restore.ps1 6>&1 | Out-String
$commands = @([regex]::Matches($out, '(?m)^  code --uninstall-extension (\S+)\r?$') | ForEach-Object { $_.Groups[1].Value })
"restore=$LASTEXITCODE $($commands.Count) $($commands[0]) $($commands -contains 'vscodevim.vim') $($out.Contains('x & cut')) $($out.Contains('Copies kept')) $($out.Contains($record))"
# An extension counts as installed even when it cannot be recorded.
$left = @([IO.File]::ReadAllLines("$env:FAKE_ROOT\extensions")) -ne 'redhat.java'
[IO.File]::WriteAllLines("$env:FAKE_ROOT\extensions", [string[]]$left)
$lock = [IO.File]::Open($record, 'Open', 'Read', 'None')
Run locked
$lock.Dispose()
# Without code on PATH, the one of Scoop is used; without both, one failure.
$bin = "$HOME\scoop\apps\vscode\current\bin"
$null = New-Item -ItemType Directory -Force $bin
Move-Item -LiteralPath "$env:FAKE_ROOT\bin\code.cmd" $bin
Run scoop
Remove-Item -LiteralPath "$bin\code.cmd"
Run none
'@
        $r = Invoke-Sandbox -Root $root -Command $command -Env @{ FAKE_FAIL = 'list-extensions' }
        $ids = @([IO.File]::ReadAllLines("$root\repo\vscode\extensions.txt") | Where-Object { $_ })
        Assert-Lines $r 'first redhat.java=Failed', 'first vscodevim.vim=Present', 'first exit=1', 'second redhat.java=Installed',
            'second exit=0', 'scoop redhat.java=Present', 'scoop exit=0', 'none code=Failed', 'none exit=1', 'Installing extension redhat.java...',
            'unlisted code=Failed', 'unlisted exit=1', 'none detail=The code command was not found. If VS Code is installed, add its bin folder to PATH and run setup again'
        Assert-Lines $r "restore=0 $($ids.Count - 1) redhat.java False False False True", 'locked redhat.java=Installed', 'locked exit=0'
        Assert-True ($r.Output -match '(?m)^locked detail=.*installed-extensions\.txt') $r.Output
        Assert-True (-not @($r.Calls -like '*--uninstall-extension*')) 'restore only prints the commands'
        Assert-Equal 1 @([regex]::Matches($r.Output, '(?m)^unlisted \S+=(Installed|Present|Failed)')).Count "nothing may be installed: $($r.Output)"
        foreach ($case in @('first', 'Installed', ($ids.Count - 2)), @('second', 'Present', ($ids.Count - 1)), @('scoop', 'Present', $ids.Count)) {
            Assert-Equal $case[2] @([regex]::Matches($r.Output, "(?m)^$($case[0]) \S+=$($case[1])\r?$")).Count "$($case[0]) $($case[1]): $($r.Output)"
        }
        $installs = @($r.Calls -like 'code --install-extension *')
        Assert-Equal ($ids.Count + 1) $installs.Count ($installs -join "`n")
        Assert-Equal 3 @($installs -eq 'code --install-extension redhat.java').Count ($installs -join "`n")
    }
    'bootstrap-fresh-rerun' = {
        # A new machine through bootstrap, then setup again in the same terminal.
        $command = @'
Get-Content -LiteralPath .\bootstrap.ps1 -Raw | Invoke-Expression
"first=$LASTEXITCODE $ErrorActionPreference"
Write-Host 'after-first'
$repo = "$HOME\my-dev-setup"
$user = "$HOME\scoop\apps\vscode\current\data\user-data\User"
$pairs = @("$HOME\.gitconfig", "$repo\git\.gitconfig"), @("$user\settings.json", "$repo\vscode\settings.json"), @("$user\keybindings.json", "$repo\vscode\keybindings.json")
"applied=$(@($pairs | Where-Object { (Get-Content -LiteralPath $_[0] -Raw) -ceq (Get-Content -LiteralPath $_[1] -Raw) }).Count)"
"installers=$(@(Get-ChildItem -LiteralPath $env:TEMP -Filter scoop-*.ps1).Count)"
"log=$([IO.File]::ReadAllText("$repo\logs\setup.log").Contains('after-first'))"
$mark = @(Get-Content -LiteralPath $env:FAKE_LOG).Count
'RERUN'
& "$repo\windows\setup.ps1"
"second=$LASTEXITCODE"
Get-Content -LiteralPath $env:FAKE_LOG | Select-Object -Skip $mark | ForEach-Object { "call=$_" }
$log = [IO.File]::ReadAllText("$repo\logs\setup.log")
"appended=$($log.Contains('Installed:') -and $log.Contains('Already present:'))"
'@
        $root = New-Sandbox -Tools winget, wsl
        $r = Invoke-Sandbox -Root $root -Command $command -Env @{ FAKE_NO_SYMLINK = '1' }
        Assert-Lines $r 'first=0 Continue', 'applied=3', 'installers=0', 'log=False', 'second=0', 'appended=True'
        $first, $second = $r.Output -split '(?m)^RERUN'
        Assert-True ($first -notmatch 'Failed') "a clean run has no failure text: $first"
        # Bootstrap installed Git, so that is all setup finds present.
        Assert-True ($first -match '(?ms)^Installed:\r?$.*^  docker\r?$.*^  redhat\.java\r?$.*^  settings\.json\r?$.*^Already present:\r?\n  git\r?$') "summary in step order: $first"
        Assert-True ($second -match '(?ms)^Already present:\r?$.*^  git\r?$.*^  docker\r?$.*^  redhat\.java\r?$') $second
        Assert-True ($second -match '(?m)^call=code --list-extensions') $second
        Assert-True ($second -notmatch '(?m)^call=.*(install|bucket add|Set-ExecutionPolicy)') "the second run installed something: $second"
        $wanted = 'Set-ExecutionPolicy Bypass Process', 'Set-ExecutionPolicy RemoteSigned CurrentUser', 'Invoke-RestMethod https://get.scoop.sh',
            'scoop-installer', 'scoop install main/git', "git clone https://github.com/mercury1605/my-dev-setup.git $root\home\my-dev-setup"
        Assert-Equal ($wanted -join "`n") (($r.Calls | Select-Object -First $wanted.Count) -join "`n") ($r.Calls -join "`n")
    }
    'setup-failure-then-restore' = {
        $root = New-ConfigSandbox
        Set-ShortLists $root
        Set-Content -LiteralPath "$root\repo\windows\install-docker.ps1" -Value "throw 'docker boom'"
        $r = Invoke-Config $root -Env @{ FAKE_NO_SYMLINK = '1'; FAKE_FAIL = 'main/maven' } -Command @'
& .\windows\setup.ps1
"setup=$LASTEXITCODE"
"applied=$((Same $git .\git\.gitconfig) -and (Same $settings .\vscode\settings.json))"
# The list of extensions cannot be read: the config comes back all the same.
$lock = [IO.File]::Open("$backup\installed-extensions.txt", 'Open', 'Read', 'None')
& .\windows\restore.ps1
"restore=$LASTEXITCODE"
"original=$((Same $git "$original\.gitconfig") -and (Same $settings "$original\settings.json")) $(Test-Path -LiteralPath "$user\keybindings.json")"
$lock.Dispose()
Write-Host 'RERUN'
& .\windows\restore.ps1
"again=$LASTEXITCODE"
'@
        $locked, $again = $r.Output -split '(?m)^RERUN'
        Assert-True ($locked -match '(?m)^Could not read .*installed-extensions\.txt') $locked
        Assert-True ($locked -notmatch '--uninstall-extension') $locked
        Assert-True ($again -match '(?m)^  code --uninstall-extension redhat\.java\r?$') $again
        Assert-Lines $r 'again=0', 'setup=1', 'Failed:', '  maven  scoop install main/maven exited with 1 and did not install it',
            '  install-docker  docker boom', '  redhat.java', 'applied=True', 'restore=0', 'original=True False'
    }
    'setup-stops-and-records' = {
        $command = @'
& .\windows\setup.ps1
"nogit=$LASTEXITCODE $(Test-Path -LiteralPath "$HOME\.gitconfig")"
Write-Host 'after-nogit'
"log=$([IO.File]::ReadAllText('.\logs\setup.log').Contains('Git is required')) $([IO.File]::ReadAllText('.\logs\setup.log').Contains('after-nogit'))"
"early=$(@(Get-Content -LiteralPath $env:FAKE_LOG) -match '^(winget|code) ')"
$env:FAKE_FAIL = ''
$null = New-Item -ItemType Directory -Force "$HOME\.my-dev-setup\backup"
Set-Content -LiteralPath "$HOME\.my-dev-setup\backup\backup.json" -Value '{'
& .\windows\setup.ps1
"badstate=$LASTEXITCODE $(Test-Path -LiteralPath "$HOME\.gitconfig")"
'@
        $root = New-Sandbox -Tools scoop, winget, wsl
        Set-ShortLists $root
        $r = Invoke-Sandbox -Root $root -Command $command -Env @{ FAKE_FAIL = 'main/git' }
        Assert-Lines $r 'nogit=1 False', 'log=True False', 'early=', 'badstate=1 False'
        Assert-True ($r.Output -match '(?m)^  install-packages  Git is required: ') $r.Output
        Assert-True ($r.Output -notmatch '(?m)^  git  ') "Git is listed once: $($r.Output)"
        Assert-True ($r.Output -match '(?m)^  apply-config  Cannot use .*backup\.json') $r.Output
    }
    'bootstrap-existing-repo' = {
        # Scoop is installed, but the terminal is older than it: no shims on PATH.
        $command = @'
$env:PATH = ($env:PATH -split ';' | Where-Object { $_ -notlike '*\scoop\shims' }) -join ';'
$null = New-Item -ItemType Directory -Force "$HOME\my-dev-setup\windows"
Set-Content -LiteralPath "$HOME\my-dev-setup\windows\setup.ps1" -Value '"stub=$($PID -eq $global:Host0) $(Get-ExecutionPolicy -Scope Process)"; exit [int]$env:FAKE_STUB'
$global:Host0 = $PID
foreach ($code in 0, 1) {
    $env:FAKE_STUB = $code
    try { Get-Content -LiteralPath .\bootstrap.ps1 -Raw | Invoke-Expression; "ran$code" } catch { "error$code=$($_.Exception.Message)" }
}
'@
        $r = Invoke-Sandbox -Root (New-Sandbox) -Command $command
        Assert-Lines $r 'stub=True Bypass', 'ran0'
        Assert-True ($r.Output -match '(?m)^error1=Setup finished with failures, see the summary above\r?$') $r.Output
        Assert-Equal 'Set-ExecutionPolicy Bypass Process;Set-ExecutionPolicy Bypass Process' ($r.Calls -join ';') 'no install, clone or pull'
    }
    'bootstrap-clone-fails' = {
        # One process for every way to stop. The line after each proves there is no exit.
        $command = @'
function Write-Warning($Message) { "warning=$Message" }
function Run($Label) {
    try { Get-Content -LiteralPath .\bootstrap.ps1 -Raw | Invoke-Expression; "$Label ran" } catch { "$Label error=$($_.Exception.Message)" }
}
# Same policy cases as install-required: the two copies of the Scoop steps stay in step.
function Try-Policy($Label, $User, $Machine) {
    $global:FakePolicy.CurrentUser = $User
    $global:FakePolicy.LocalMachine = $Machine
    Run $Label
    "$Label user=$($global:FakePolicy.CurrentUser)"
}
# Known at once, so nothing is installed or changed first.
$null = New-Item -ItemType Directory "$HOME\my-dev-setup"
Run other
"other-calls=$(Test-Path -LiteralPath $env:FAKE_LOG)"
Remove-Item -LiteralPath "$HOME\my-dev-setup"
Try-Policy allowed Undefined RemoteSigned
Try-Policy signed Undefined AllSigned
Try-Policy both Restricted Restricted
& { function Set-ExecutionPolicy { throw 'policy is locked' }; Try-Policy locked Undefined Undefined }
"installers=$(@(Get-ChildItem -LiteralPath $env:TEMP -Filter scoop-*.ps1).Count)"
$env:FAKE_FAIL = 'main/git'; Run nogit
$env:FAKE_FAIL = 'clone'; Run clone
'@
        $r = Invoke-Sandbox -Root (New-Sandbox -Tools @()) -Command $command -Env @{ FAKE_FAIL = 'scoop-installer' }
        Assert-Lines $r 'allowed error=The Scoop installer exited with 1', 'allowed user=Undefined', 'signed user=Undefined',
            'both user=RemoteSigned', 'locked user=Undefined', 'locked error=The Scoop installer exited with 1', 'installers=0'
        $warnings = @($r.Output -split '\r?\n' -match '^warning=')
        Assert-Lines $r 'other-calls=False'
        Assert-Equal 3 $warnings.Count "warnings for AllSigned and a locked policy only: $($r.Output)"
        Assert-True ($warnings[0] -match 'AllSigned' -and $warnings[1] -match 'this terminal.*policy is locked' -and $warnings[2] -match 'policy is locked') $r.Output
        Assert-True ($r.Output -match "(?m)^nogit error=Git is required") $r.Output
        Assert-True ($r.Output -match '(?m)^clone error=git clone .* exited with 1') $r.Output
        Assert-True ($r.Output -match '(?m)^other error=.*my-dev-setup.*windows\\setup\.ps1') $r.Output
        Assert-Equal 1 @($r.Calls -like 'git clone *').Count ($r.Calls -join "`n")
        # Once for 'both', once for 'nogit': the locked case leaves no policy behind.
        Assert-Equal 2 @($r.Calls -like 'Set-ExecutionPolicy RemoteSigned *').Count ($r.Calls -join "`n")
    }
    'scripts-scoop-steps' = {
        # bootstrap.ps1 cannot dot-source lib.ps1, so it holds a copy of these lines.
        $copies = foreach ($file in "$Repo\windows\lib.ps1", "$Repo\bootstrap.ps1") {
            $text = @(Get-Content -LiteralPath $file | ForEach-Object { $_.Trim() }) -join "`n"
            $block = [regex]::Match($text, '(?ms)^\$blocked = .*?Scoop is still not available[^\n]*')
            Assert-True $block.Success "no Scoop steps in $file"
            , ($block.Value -split "`n")
        }
        $lib, $bootstrap = $copies
        for ($i = 0; $i -lt [Math]::Max($lib.Count, $bootstrap.Count); $i++) {
            Assert-True ($lib[$i] -ceq $bootstrap[$i]) "Scoop steps differ: lib.ps1 '$($lib[$i])', bootstrap.ps1 '$($bootstrap[$i])'"
        }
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
        $bad = @($bad) + @(Get-ForbiddenCalls $Repo)
        Assert-True (-not $bad) ($bad -join "`n")
    }
}

foreach ($part in 1..$GuardParts) { $Scenarios["hook-guard-$part"] = [scriptblock]::Create("Test-Guard $part") }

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

# Runs one process per name, at most $Limit at once. Each name gets exactly one
# result, in the order of the names. A process that crashed, timed out or did not
# report is a FAIL.
function Invoke-Pool([string[]]$Names, [scriptblock]$NewInfo, [int]$Limit, [int]$Seconds) {
    $running = @{}
    $done = @{}
    $next = 0
    $printed = 0
    while ($printed -lt $Names.Count) {
        while ($next -lt $Names.Count -and $running.Count -lt $Limit) {
            $child = Start-Child (& $NewInfo $Names[$next])
            $child.Clock = [Diagnostics.Stopwatch]::StartNew()
            $running[$next] = $child
            $next++
        }
        $ready = @($running.Keys | Where-Object { $running[$_].Process.HasExited -or $running[$_].Clock.Elapsed.TotalSeconds -ge $Seconds })
        if ($ready.Count -eq 0) { Start-Sleep -Milliseconds 100; continue }
        foreach ($i in $ready) {
            $child = $running[$i]
            $running.Remove($i)
            $result = Wait-Child $child ([Math]::Max(0, $Seconds - [int]$child.Clock.Elapsed.TotalSeconds))
            $lines = @($result.Output -split '\r?\n' | Where-Object { $_ })
            $made = @($lines -match '^  sandbox made: ' | ForEach-Object { $_ -replace '^  sandbox made: ' })
            $lines = @($lines -notmatch '^  sandbox made: ')
            # Wait-Child only got what was left of the limit.
            if ($result.TimedOut) { $lines = @($lines -replace '^TIMEOUT after \d+s$', "TIMEOUT after ${Seconds}s") }
            $verdict = @($lines -match "^(PASS|FAIL|SKIP) $Current $([regex]::Escape($Names[$i]))( \(|$)")
            $code = if ($result.TimedOut) { -1 } else { $child.Process.ExitCode }
            if ($verdict.Count -ne 1 -or $code -ne [int]($verdict[0] -like 'FAIL *')) {
                $lines = @("FAIL $Current $($Names[$i])", "  worker exit code $code") + @($lines | ForEach-Object { "  $_" })
                $lines += @($made | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { "  sandbox left behind: $_" })
            }
            $done[$i] = $lines
        }
        while ($done.ContainsKey($printed)) { $done[$printed]; $printed++ }
    }
}

if ($Worker) {
    if ($env:MDS_TEST_CHILD -ne 'worker') { throw 'Refusing -Worker outside a pool: a harness child may not start one.' }
    # Anything this scenario starts may neither fan out nor pool.
    $env:MDS_TEST_CHILD = 'scenario'
    $lines = @(Invoke-Scenario $Worker $Scenarios[$Worker])
    $lines
    if ($lines -match '^FAIL') { exit 1 }
    exit 0
}

$targets = @(if ($Shell -eq 'both') { 'powershell', 'pwsh' } else { $Shell })
if ($targets.Count -gt 1 -or $targets[0] -ne $Current) {
    # Independent of the comparison above: a harness child never starts another.
    if ($env:MDS_TEST_CHILD) { throw 'Refusing to start a harness from a harness child (MDS_TEST_CHILD is set).' }
    $hooksRun = $false
    $children = foreach ($target in $targets) {
        $command = Get-Command $target -ErrorAction SilentlyContinue
        if (-not $command) { Write-Host "SKIP $target *"; continue }
        $info = [Diagnostics.ProcessStartInfo]::new($command.Source)
        $info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Shell $target -Filter `"$Filter`""
        # Hooks always start through powershell.exe, so one harness is enough.
        if ($hooksRun) { $info.Arguments += ' -SkipHooks' }
        $hooksRun = $true
        # A PSModulePath from the other edition breaks module loading.
        $info.EnvironmentVariables.Remove('PSModulePath')
        $info.EnvironmentVariables['MDS_TEST_CHILD'] = '1'
        Start-Child $info
    }
    $exit = 0
    foreach ($child in $children) {
        $result = Wait-Child $child 300
        Write-Host -NoNewline $result.Output
        if ($result.TimedOut -or $child.Process.ExitCode -ne 0) { $exit = 1 }
    }
    exit $exit
}

if ($env:MDS_TEST_CHILD -and $env:MDS_TEST_CHILD -ne '1') { throw 'Refusing to start a pool from a harness child (MDS_TEST_CHILD is set).' }
$before = @(Get-RealState)
$failed = $false
$names = @($Scenarios.Keys | Where-Object { $_ -like $Filter })
# The long ones start first, or everything else ends up waiting for them.
$names = @($names -like 'hook-guard-*') + @($names -notlike 'hook-guard-*')
if (-not $names) { "FAIL $Current no scenario matches '$Filter'"; $failed = $true }
$skipped = @(if ($SkipHooks) { $names | Where-Object { $_ -like 'hook-*' -or $_ -eq 'harness-hook-limit' } })
$skipped | ForEach-Object { "SKIP $Current $_ (same check in either shell; the other one runs it)" }
$results = $skipped.Count
# 6 per shell, 12 with both shells: this machine is short on RAM.
Invoke-Pool @($names | Where-Object { $skipped -notcontains $_ }) {
    param($name)
    $info = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Shell $Current -Worker $name"
    $info.EnvironmentVariables['MDS_TEST_CHILD'] = 'worker'
    $info
} -Limit 6 -Seconds 150 | ForEach-Object {
    $_
    if ($_ -match '^(PASS|FAIL|SKIP) ') { $results++ }
    if ($_ -match '^FAIL') { $failed = $true }
}
if ($results -ne $names.Count) { "FAIL $Current $results results for $($names.Count) scenarios"; $failed = $true }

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
