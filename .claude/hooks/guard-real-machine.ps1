# PreToolUse (Bash|PowerShell): denies running setup or installing packages on this machine.
# ponytail: guards against mistakes, not evasion (variables, aliases and script files pass).
$ErrorActionPreference = 'Stop'

$Script = '(^|[\\/])(setup|bootstrap|restore|apply-[\w-]+|install-[\w-]+)\.ps1'

function Get-Bare([string]$Token) { $Token -replace '^(["''])(.*)\1$', '$2' }

# The words of each simple command. Quoted text stays one word.
function Get-Commands([string]$Text) {
    $Text = $Text -replace '(?ms)<<-?[ \t]*["'']?(\w+)["'']?.*?^[ \t]*\1[ \t]*\r?$', ''
    $words = @()
    foreach ($match in [regex]::Matches($Text, '"(?:\\"|`"|[^"])*"|''[^'']*''|[;|&(){}\r\n]|[^\s"'';|&(){}]+')) {
        if ($match.Value -match '^[;|&(){}\r\n]$') {
            if ($words) { , $words; $words = @() }
        } else {
            $words += $match.Value
        }
    }
    if ($words) { , $words }
}

# Returns why the command is denied, or nothing.
function Test-Words([string[]]$Words) {
    if ($Words[0] -eq '.') { $Words = @($Words | Select-Object -Skip 1) }
    if (-not $Words) { return }
    $head = Get-Bare $Words[0]
    if ($head -match "$Script$") { return 'This runs a setup script on the real machine.' }
    $name = ($head -split '[\\/]')[-1] -replace '\.(exe|cmd|ps1)$'
    $rest = @($Words | Select-Object -Skip 1)
    $line = @($rest | ForEach-Object { Get-Bare $_ }) -join ' '

    if ($name -match '^(powershell|pwsh|cmd|bash|sh)$') {
        while ($rest -and $rest[0] -match '^(-|/c$)') {
            $skip = if ($rest[0] -match '^-(ex|ep|executionpolicy|w|windowstyle|version)') { 2 } else { 1 }
            $rest = @($rest | Select-Object -Skip $skip)
        }
        if (-not $rest) { return }
        $first = Get-Bare $rest[0]
        if ($first -match "$Script$") { return 'This runs a setup script on the real machine.' }
        # A quoted first word is a command line of its own.
        if ($first -cne $rest[0]) { return Test-Command $first }
        return Test-Words $rest
    }
    if (($name -eq 'scoop' -and $line -match '^(install|uninstall|update|reset|bucket (add|rm))\b') -or
        ($name -match '^(winget|choco)$' -and $line -match '^(install|uninstall|upgrade|import)\b') -or
        ($name -match '^code(-insiders)?$' -and $line -match '(^| )--(un)?install-extension\b')) {
        return 'This changes the software installed on the real machine.'
    }
}

function Test-Command([string]$Text) {
    $heads = @()
    foreach ($words in Get-Commands $Text) {
        $reason = Test-Words $words
        if ($reason) { return $reason }
        $heads += Get-Bare $words[0]
    }
    if (($heads -match '^(iex|Invoke-Expression)$') -and
        ($Text -match "$Script|DownloadString" -or ($heads -match '^(irm|iwr|curl|wget|Invoke-RestMethod|Invoke-WebRequest)$'))) {
        return 'This runs downloaded or setup code on the real machine.'
    }
}

try {
    $reader = New-Object IO.StreamReader([Console]::OpenStandardInput(), [Text.Encoding]::UTF8)
    $command = ($reader.ReadToEnd() | ConvertFrom-Json).tool_input.command
    if ($command -isnot [string]) { throw 'no command' }
    $reason = Test-Command $command
} catch {
    $reason = 'The hook could not read its input.'
}

if ($reason) {
    # Every reason is a literal above, so no JSON escaping is needed.
    '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"' +
        $reason + ' Test through the sandbox instead: windows/test.ps1. If the user wants it run for real, ask them to run it."}}'
}
exit 0
