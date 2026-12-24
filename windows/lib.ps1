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

# Scoop writes this file last, so an interrupted install does not count. Scoop 0.6.0
# renamed it from install.json; apps installed before that keep the old name.
function Test-ScoopApp([Parameter(Mandatory)][string]$Name) {
    $current = "$(Get-ScoopRoot)\apps\$Name\current"
    (Test-Path -LiteralPath "$current\scoop-install.json") -or (Test-Path -LiteralPath "$current\install.json")
}

# Scoop creates the folder of a bucket before it clones, so the folder alone proves nothing.
function Test-ScoopBucket([Parameter(Mandatory)][string]$Name) {
    $folder = "$(Get-ScoopRoot)\buckets\$Name"
    # As in Scoop: without a "bucket" folder, the manifests are in the root.
    $nested = Test-Path -LiteralPath "$folder\bucket"
    if ($nested) { $folder = "$folder\bucket" }
    if (-not (Test-Path -LiteralPath $folder)) { return $false }
    # Stop: a folder that cannot be read must not pass for an empty one.
    $files = Get-ChildItem -LiteralPath $folder -Filter *.json -File -Recurse:$nested -ErrorAction Stop
    # The buckets have a .markdownlint.json in their root.
    [bool]($files | Where-Object { $_.Name -notlike '.*' } | Select-Object -First 1)
}

# True when the tool is there, whether Scoop or something else installed it.
function Test-ToolInstalled([Parameter(Mandatory)]$Tool) {
    if (Test-ScoopApp $Tool.Name) { return $true }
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
    foreach ($key in $keys) {
        # A malformed value can throw despite SilentlyContinue: then the tool is not found there.
        try { $found = Get-ItemProperty $key -Name DisplayName -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like $Tool.App } }
        catch { Write-Host "Could not read ${key}: $($_.Exception.Message)"; continue }
        if ($found) { return $true }
    }
    $false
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

# bootstrap.ps1 repeats these steps because it runs through iex; keep the two in step.
function Install-Scoop {
    $ErrorActionPreference = 'Stop'
    # A terminal older than the Scoop install does not have its shims on PATH.
    $shims = "$(Get-ScoopRoot)\shims"
    if (($env:PATH -split ';') -notcontains $shims) { $env:PATH += ";$shims" }
    if (Get-Command scoop -ErrorAction SilentlyContinue) { return }
    Write-Host 'Installing Scoop...'

    $blocked = 'Undefined', 'Restricted'
    $policy = "$(Get-ExecutionPolicy -Scope CurrentUser)"
    $machine = "$(Get-ExecutionPolicy -Scope LocalMachine)"
    $reason = ''
    # A policy the owner set for the machine is not overridden.
    if ($blocked -contains $policy -and $blocked -contains $machine) {
        # Under a Process-scope Bypass this throws although it wrote the value, so read it back.
        try { Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force } catch { $reason = $_.Exception.Message }
        $policy = "$(Get-ExecutionPolicy -Scope CurrentUser)"
    }
    # CurrentUser wins over LocalMachine. Group Policy wins over both and is left alone.
    if ($policy -eq 'Undefined') { $policy = $machine }
    if (($blocked + 'AllSigned') -contains $policy) {
        Write-Warning "The execution policy is $policy, so scoop may not run in a new shell. $reason"
    }

    $installer = "$env:TEMP\scoop-$([IO.Path]::GetRandomFileName()).ps1"
    try {
        Invoke-RestMethod https://get.scoop.sh -OutFile $installer
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installer)
        $user = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
        if ($user.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { $arguments += '-RunAsAdmin' }
        # A child process: the installer uses break, which would end this script silently.
        & (Get-Process -Id $PID).Path @arguments | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "The Scoop installer exited with $LASTEXITCODE" }
    } finally {
        if (Test-Path -LiteralPath $installer) { Remove-Item -LiteralPath $installer }
    }

    if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) { throw 'Scoop is still not available after its installer ran' }
}

# Scoop's VS Code is portable: it reads its settings from its own folder.
function Get-VsCodeUserDir {
    if (Test-ScoopApp vscode) { "$(Get-ScoopRoot)\apps\vscode\current\data\user-data\User" } else { "$env:APPDATA\Code\User" }
}

# The config files of this repo and where they go.
function Get-ConfigFiles {
    $repo = Split-Path $PSScriptRoot
    $user = Get-VsCodeUserDir
    [pscustomobject]@{ Source = "$repo\git\.gitconfig"; Destination = "$env:USERPROFILE\.gitconfig" }
    [pscustomobject]@{ Source = "$repo\vscode\settings.json"; Destination = "$user\settings.json" }
    [pscustomobject]@{ Source = "$repo\vscode\keybindings.json"; Destination = "$user\keybindings.json" }
}

# The functions below handle the owner's files. They use [IO.File] because it treats
# links alike on 5.1 and 7: Copy reads through one, Delete removes only the link.
# [IO.File]::Copy without overwrite also never writes through a link.

function Get-BackupDir { "$env:USERPROFILE\.my-dev-setup\backup" }

# The extensions setup installed itself, one id per line. Only the user deletes this file.
function Get-ExtensionRecord { "$(Get-BackupDir)\installed-extensions.txt" }

function Save-InstalledExtension([Parameter(Mandatory)][string]$Id) {
    $null = [IO.Directory]::CreateDirectory((Get-BackupDir))
    # Line breaks on both sides: a line that was cut short must not swallow this one.
    [IO.File]::AppendAllText((Get-ExtensionRecord), "`r`n$Id`r`n")
}

# Unlike Test-Path, throws when the answer is unknown. True for a link that leads nowhere.
function Test-FileExists([string]$Path) {
    try { $null = [IO.File]::GetAttributes($Path); $true }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { $false }
}

# The content in a form that -ceq can compare; $null when there is none.
function Read-Base64([string]$Path) {
    try { [Convert]::ToBase64String([IO.File]::ReadAllBytes($Path)) }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { return $null }
}

# The target of a symlink as it is stored, maybe relative; $null for anything else.
function Get-LinkTarget([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.LinkType -ne 'SymbolicLink') { return $null }
    $target = @($item.Target)[0]
    if (-not $target) { throw "Cannot read the target of the link $Path" }
    $target
}

# What a link at Path to Target shows; $null when the target does not exist.
function Read-LinkBase64([string]$Path, [string]$Target) {
    # "\dir\file" is on the drive of the link, not of the current directory.
    if ($Target -match '^\\(?![\\?])') { $Target = [IO.Path]::GetPathRoot($Path).TrimEnd('\') + $Target }
    Read-Base64 ([IO.Path]::Combine([IO.Path]::GetDirectoryName($Path), $Target))
}

function New-FileLink([string]$Path, [string]$Target) {
    if ($Target -notmatch '^(\w:\\|\\\\)') {
        # New-Item in 5.1 makes a relative target absolute. Delayed expansion (!) keeps
        # cmd from interpreting characters such as % and & in the paths.
        $env:MDS_LINK = "`"$Path`""
        $env:MDS_TARGET = "`"$Target`""
        try { $output = cmd /d /v:on /c 'mklink !MDS_LINK! !MDS_TARGET!' 2>&1 }
        finally { $env:MDS_LINK = $env:MDS_TARGET = $null }
        if ($LASTEXITCODE -ne 0) { throw "mklink: $output" }
        return
    }
    # Only 5.1 expands wildcards in -Target.
    if ($PSVersionTable.PSEdition -ne 'Core') { $Target = [WildcardPattern]::Escape($Target) }
    $null = New-Item -ItemType SymbolicLink -Path $Path -Target $Target -ErrorAction Stop
}

function Remove-OneFile([string]$Path) {
    $attributes = [IO.File]::GetAttributes($Path)
    if (($attributes -band [IO.FileAttributes]::ReadOnly) -and -not ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
        [IO.File]::SetAttributes($Path, 'Normal')
    }
    [IO.File]::Delete($Path)
}

# Never overwrites. Returns once the copy is on disk and has the same content.
function Copy-Verified([string]$From, [string]$To) {
    [IO.File]::Copy($From, $To)
    [IO.File]::SetAttributes($To, 'Normal')
    $stream = [IO.File]::Open($To, 'Open', 'ReadWrite')
    try { $stream.Flush($true) } finally { $stream.Dispose() }
    if ((Read-Base64 $From) -cne (Read-Base64 $To)) { throw "$To differs from $From after copying" }
}

# Copies a file into the backup folder under a free name, and returns that name.
function Save-Copy([string]$Path, [switch]$Original) {
    $folder = Get-BackupDir
    $null = [IO.Directory]::CreateDirectory($folder)
    $leaf = [IO.Path]::GetFileName($Path)
    $stamped = "$leaf.$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    for ($i = 0; ; $i++) {
        $name = if ($Original) { "$i-$leaf" } elseif ($i) { "$stamped-$i" } else { $stamped }
        if (-not (Test-FileExists "$folder\$name")) { break }
    }
    Copy-Verified $Path "$folder\$name"
    $name
}

# Without backup.json, a failed swap left the list as .old, or complete as .tmp.
function Get-BackupEntries {
    $json = "$(Get-BackupDir)\backup.json"
    $file = $json, "$json.old", "$json.tmp" | Where-Object { Test-FileExists $_ } | Select-Object -First 1
    if (-not $file) { return }
    $text = [IO.File]::ReadAllText($file)
    try {
        $state = $text | ConvertFrom-Json
        if ($null -eq $state.files) { throw 'it has no list of files' }
        foreach ($entry in $state.files) {
            # A missing "backup" must not pass for null, which means: delete the file.
            foreach ($name in 'path', 'backup', 'link') {
                if (-not $entry -or -not $entry.PSObject.Properties[$name]) { throw "an entry has no '$name'" }
            }
            if (-not $entry.path -or $entry.backup -ceq '' -or ($entry.link -and -not $entry.backup)) { throw 'an entry has an empty value' }
        }
    } catch {
        # Cut short during the very first write, so nothing had been replaced yet.
        if ($file -eq "$json.tmp") { return }
        throw "Cannot use ${file}: $($_.Exception.Message)"
    }
    # The next write starts with a new .tmp, which may be the only list.
    if ($file -ne $json) { [IO.File]::Move($file, $json) }
    $state.files
}

function Save-BackupEntries([object[]]$Entries) {
    $file = "$(Get-BackupDir)\backup.json"
    if (-not $Entries) {
        # backup.json goes last: without it, the others would count as the list.
        "$file.tmp", "$file.old", $file | ForEach-Object { [IO.File]::Delete($_) }
        return
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(([pscustomobject]@{ files = $Entries } | ConvertTo-Json -Depth 5))
    $stream = [IO.File]::Create("$file.tmp")
    try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
    # A failed Replace without a backup name can lose both the old and the new file.
    if (Test-FileExists $file) { [IO.File]::Replace("$file.tmp", $file, "$file.old") } else { [IO.File]::Move("$file.tmp", $file) }
    [IO.File]::Delete("$file.old")
}

# Replaces Destination by a link to Source, or a copy. At every point the owner's
# original is either still in place or listed in backup.json. Pass absolute paths;
# they are recorded as given, because 5.1 and 7 expand short names differently.
function Install-ConfigFile {
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination)
    $ErrorActionPreference = 'Stop'
    $wanted = Read-Base64 $Source
    if ($null -eq $wanted) { throw "$Source is missing from the repo" }
    $entries = @(Get-BackupEntries)
    $exists = Test-FileExists $Destination
    $current = Read-Base64 $Destination

    if (-not ($entries | Where-Object { $_.path -eq $Destination })) {
        $entry = [pscustomobject]@{ path = $Destination; backup = $null; link = $null }
        if ($exists) {
            if ($null -eq $current) { throw "$Destination is a link to a missing file, so it cannot be backed up" }
            $entry.link = Get-LinkTarget $Destination
            if ($entry.link -and (Read-LinkBase64 $Destination $entry.link) -cne $current) {
                throw "$Destination does not show the content of its target $($entry.link)"
            }
            $entry.backup = Save-Copy $Destination -Original
        }
        $null = [IO.Directory]::CreateDirectory((Get-BackupDir))
        Save-BackupEntries ($entries + $entry)
    } elseif ($null -ne $current -and $current -cne $wanted) {
        $null = Save-Copy $Destination
    }

    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Destination))
    if ($exists) { Remove-OneFile $Destination }
    try { New-FileLink $Destination $Source }
    catch {
        Write-Host "Copying $Destination, no symlink: $($_.Exception.Message)"
        Copy-Verified $Source $Destination
    }
    if ((Read-Base64 $Destination) -cne $wanted) { throw "$Destination differs from $Source after applying" }
}

function Restore-ConfigFile([Parameter(Mandatory)]$Entry) {
    $path = $Entry.path
    $exists = Test-FileExists $path
    $wanted = $null
    if ($Entry.backup) {
        $original = "$(Get-BackupDir)\$($Entry.backup)"
        $wanted = Read-Base64 $original
        if ($null -eq $wanted) { throw "its backup $original is missing" }
        # Already back. A link must also still lead to the content, or the backup is the last copy.
        if ($exists -and (Get-LinkTarget $path) -eq $Entry.link -and (Read-Base64 $path) -ceq $wanted) { return }
    }
    # Read before anything is removed: a locked target must fail here, for a later retry.
    $target = if ($Entry.link) { Read-LinkBase64 $path $Entry.link }
    if ($exists) {
        # What the owner wrote after setup is theirs too.
        $current = Read-Base64 $path
        $known = @($wanted) + @(Get-ConfigFiles | ForEach-Object { Read-Base64 $_.Source })
        if ($null -ne $current -and $known -cnotcontains $current) { $null = Save-Copy $path }
        Remove-OneFile $path
    }
    if (-not $Entry.backup) { return }

    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    if ($Entry.link) {
        try {
            if ($null -eq $target) { throw 'the target is missing' }
            # The target changed since setup: keep what the owner had then as well.
            if ($target -cne $wanted) { $null = Save-Copy $original }
            New-FileLink $path $Entry.link
            if ((Read-Base64 $path) -cne $target) { throw 'the new link shows something else' }
            return
        } catch { Write-Host "$path was a link to $($Entry.link), restoring it as a file: $($_.Exception.Message)" }
    }
    Copy-Verified $original $path
}

# Returns the paths that could not be restored. They stay in backup.json for the next
# run, and so does a file that is back but could not be removed from it.
function Restore-ConfigFiles {
    $ErrorActionPreference = 'Stop'
    $entries = @(Get-BackupEntries)
    foreach ($entry in $entries) {
        try {
            Restore-ConfigFile $entry
        } catch {
            Write-Host "Could not restore $($entry.path): $($_.Exception.Message)"
            $entry.path
            continue
        }
        try {
            $left = @($entries | Where-Object { $_.path -ne $entry.path })
            Save-BackupEntries $left
            $entries = $left
        } catch {
            Write-Host "$($entry.path) is back, but backup.json could not be updated: $($_.Exception.Message)"
            continue
        }
        # Only now is the original back in place and no longer needed here.
        if ($entry.backup) {
            try { [IO.File]::Delete("$(Get-BackupDir)\$($entry.backup)") }
            catch { Write-Host "Restored $($entry.path), but its backup is still there: $($_.Exception.Message)" }
        }
    }
}
