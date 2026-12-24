# PreToolUse (Bash|PowerShell|Monitor): denies running setup or installing packages on this machine.
# ponytail: guards against mistakes, not evasion (variables, aliases and script files pass).
$ErrorActionPreference = 'Stop'

# Every rule below needs one of these words; input without them is not parsed. Change both together.
$PreFilter = 'ps1|scoop|winget|choco|code|iex|Invoke-Expression'
$Script = '(^|[\\/\s])(setup|bootstrap|restore|apply-[\w-]+|install-[\w-]+)\.ps1'
$Download = 'irm|iwr|curl|wget|Invoke-RestMethod|Invoke-WebRequest'
$Shells = '(?<![\w.-])(bash|sh|pwsh|powershell|cmd|iex)(\.exe)?(?![\w.-])'
$RunsScript = 'This runs a setup script on the real machine.'
$Installs = 'This changes the software installed on the real machine.'
$RunsDownload = 'This runs downloaded or setup code on the real machine.'

function Get-Bare([string]$Token) { $Token -replace '(?s)^(["''])(.*)\1$', '$2' }

# Joins continued lines and drops heredoc and here-string bodies, unless a shell reads them.
function Get-Code([string]$Text) {
    $Text = $Text -replace '(?<=\s)[\\`]\r?\n', ' '
    $Text = [regex]::Replace($Text, '(?ms)^(?<open>[^\r\n]*?)@(?<q>["''])\r?\n(?<body>.*?)^\k<q>@(?<tail>[^\r\n]*)', {
            param($m)
            $line = $m.Groups['open'].Value + $m.Groups['tail'].Value
            if ($line -match $Shells) { $m.Groups['open'].Value, $m.Groups['body'].Value, $m.Groups['tail'].Value -join "`n" } else { $line }
        })
    [regex]::Replace($Text, '(?ms)^(?<open>[^\r\n]*?)<<-?[ \t]*["'']?(?<tag>\w+)["'']?(?<tail>[^\r\n]*)\r?\n.*?^[ \t]*\k<tag>[ \t]*\r?$', {
            param($m)
            $line = $m.Groups['open'].Value + $m.Groups['tail'].Value
            if ($line -match $Shells) { $m.Value } else { $line }
        })
}

# The words of each simple command. Quoted text stays in its word, redirect signs are
# dropped, and a leading & is kept to show that the first word is invoked.
function Get-Commands([string]$Text) {
    $words = @()
    foreach ($match in [regex]::Matches((Get-Code $Text), '\d*>+&?\d*|<+|(?:"(?:\\"|`"|[^"])*"|''[^'']*''|[^\s"'';|&(){}<>])+|[;|&(){}\r\n]')) {
        if ($match.Value -match '^[;|&({}\r\n]$') {
            if ($words) { , $words; $words = @() }
            if ($match.Value -eq '&') { $words = @('&') }
        } elseif ($match.Value -notmatch '^(\)|<+|\d*>+&?\d*)$') {
            $words += $match.Value
        }
    }
    if ($words) { , $words }
}

# Returns why the command is denied, or nothing.
function Test-Words([string[]]$Words, [bool]$Invoked) {
    # Skip what can stand in front of a command: keywords, assignments, wrappers and their options.
    $wrapped = $xargs = $false
    for ($i = 0; $i -lt $Words.Count; $i++) {
        $word = $Words[$i]
        if ($word -match '^[&.]$') { $Invoked = $true }
        elseif ($word -match '^\$[\w:.]+\+?=(.+)$') { $Words[$i] = $Matches[1]; $i-- }
        elseif ($word -match '^(env|time|timeout|nohup|sudo|exec|xargs)$') { $wrapped = $true; $xargs = $word -eq 'xargs' }
        elseif ($xargs -and $word -cmatch '^-[adI]$') { $i++ }
        elseif (-not ($word -match '^(do|then|else|elif|if|while|until|!|\+?=|\$[\w:.]+(\+?=)?|[A-Za-z_]\w*\+?=.*)$' -or
                ($wrapped -and $word -match '^(-.*|\d+[smhd]?)$'))) { break }
    }
    $Words = @($Words | Select-Object -Skip $i)
    if (-not $Words) { return }

    $head = Get-Bare $Words[0]
    # PowerShell does not run a bare quoted string.
    if (($Invoked -or $Words[0] -notmatch '^["'']') -and $head -match "$Script$") { return $RunsScript }
    $name = ($head -split '[\\/]')[-1] -replace '\.(exe|cmd|ps1)$'
    $rest = @($Words | Select-Object -Skip 1)
    $line = @($rest | ForEach-Object { Get-Bare $_ }) -join ' '
    $script:Heads += $head

    if ($name -match '^(powershell|pwsh|cmd|bash|sh)$') {
        while ($rest -and $rest[0] -match '^(-|//?[ck]$)') {
            $skip = if ($rest[0] -match '^-(ex|ep|w|v|o|inp|if|config|custom)') { 2 } else { 1 }
            $rest = @($rest | Select-Object -Skip $skip)
        }
        if (-not $rest) { return }
        $first = Get-Bare $rest[0]
        # A script path, which may hold spaces; other text with spaces is a command line.
        if ($first -match "$Script$" -and ($first -notmatch '\s' -or $first -match '^([a-z]:|\.{0,2}[\\/])')) { return $RunsScript }
        if ($first -cne $rest[0]) { return Test-Command $first }
        return Test-Words $rest $true
    }
    if ($name -match '^(iex|Invoke-Expression)$' -and $rest -and $rest[0] -match '^["'']') { return Test-Command (Get-Bare $rest[0]) }
    if ($name -match '^(start|saps|Start-Process)$' -and $line -match "$Script|\b(scoop|winget|choco)\b|--(un)?install-extension") {
        return 'This starts setup or a package manager on the real machine.'
    }
    if (($name -eq 'scoop' -and $line -match '^(install|uninstall|update|reset|bucket (add|rm))\b') -or
        ($name -match '^(winget|choco)$' -and $line -match '^(install|uninstall|upgrade|import)\b') -or
        ($name -match '^code(-insiders)?$' -and $line -match '(^| )--(un)?install-extension\b')) {
        return $Installs
    }
}

function Test-Command([string]$Text) {
    $outer = $script:Heads
    $script:Heads = @()
    foreach ($words in Get-Commands $Text) {
        $reason = Test-Words $words $false
        if ($reason) { return $reason }
    }
    $heads = $script:Heads
    $script:Heads = $outer
    if (($heads -match '^(iex|Invoke-Expression)$') -and $Text -match "(?<![\w-])($Download)(?![\w-])|DownloadString|$Script") { return $RunsDownload }
    if (($heads -match "^($Download)$") -and ($heads -match '(?<!(^|[\\/])test)\.ps1$')) { return $RunsDownload }
}

try {
    # ::new, because New-Object loads a module and this runs before every command.
    $raw = [IO.StreamReader]::new([Console]::OpenStandardInput()).ReadToEnd()
    if ($raw -match '"command"\s*:' -and $raw -notmatch $PreFilter) { exit 0 }
    $toolInput = ($raw | ConvertFrom-Json).tool_input
    # A WebSocket watch of the Monitor tool runs no command.
    if ($toolInput.ws) { exit 0 }
    if ($toolInput.command -isnot [string]) { throw 'no command' }
    $reason = Test-Command $toolInput.command
} catch {
    $reason = 'The hook could not read its input.'
}

if ($reason) {
    # Every reason is a literal above, so no JSON escaping is needed.
    '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"' +
        $reason + ' Test through the sandbox instead: windows/test.ps1. If the user wants it run for real, ask them to run it."}}'
}
exit 0
