# PostToolUse (Edit|Write): a .ps1 file must parse in Windows PowerShell 5.1 and be ASCII.
$ErrorActionPreference = 'Stop'

$reader = New-Object IO.StreamReader([Console]::OpenStandardInput(), [Text.Encoding]::UTF8)
$file = ($reader.ReadToEnd() | ConvertFrom-Json).tool_input.file_path
if ($file -notlike '*.ps1' -or -not (Test-Path -LiteralPath $file)) { exit 0 }

$errors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$errors)
$problems = @($errors | ForEach-Object { "${file}:$($_.Extent.StartLineNumber): $($_.Message)" })
if ([IO.File]::ReadAllBytes($file) -gt 127) { $problems += "${file}: non-ASCII character (Windows PowerShell 5.1 misreads it)" }

if (-not $problems) { exit 0 }
[Console]::Error.WriteLine($problems -join "`n")
exit 2
