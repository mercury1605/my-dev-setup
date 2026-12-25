# Fake scoop. Lives at <scoop>\shims\scoop.ps1 inside the sandbox.
Add-Content -LiteralPath $env:FAKE_LOG -Value "scoop $args" -Encoding UTF8
$root = Split-Path $PSScriptRoot
$fail = "$env:FAKE_FAIL" -split ';'

if ($args[0] -eq 'install') {
    foreach ($package in $args | Select-Object -Skip 1 | Where-Object { $_ -notlike '-*' }) {
        if ($fail -contains $package) { exit 1 }
        # Real Scoop can exit 0 after a failed install.
        if ($fail -contains "silent:$package") { continue }
        if ($fail -contains "throw:$package") { throw "cannot download $package" }
        $bucket, $name = if ($package -like '*/*') { $package -split '/' } else { 'main', $package }
        # Like the real one, it needs a manifest, not just the folder of the bucket.
        if (-not (Get-ChildItem -LiteralPath "$root\buckets\$bucket\bucket" -Filter *.json -ErrorAction SilentlyContinue)) { exit 1 }
        $current = "$root\apps\$name\current"
        New-Item -ItemType Directory -Force $current | Out-Null
        Set-Content -LiteralPath "$current\scoop-install.json" -Value '{}'
        if ($name -eq 'git') {
            Copy-Item -LiteralPath "$env:FAKE_ROOT\fakes\git.cmd" "$root\shims"
        }
        if ($name -eq 'vscode') {
            New-Item -ItemType Directory -Force "$current\data", "$current\bin" | Out-Null
            Copy-Item -LiteralPath "$env:FAKE_ROOT\fakes\code.cmd" "$current\bin"
        }
    }
}

if ($args[0] -eq 'bucket' -and $args[1] -eq 'add') {
    $bucket = "$root\buckets\$($args[2])"
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { exit 1 }
    if (Test-Path -LiteralPath $bucket) { exit 2 }
    if ($fail -contains $args[2]) { exit 1 }
    New-Item -ItemType Directory -Force "$bucket\bucket" | Out-Null
    Set-Content -LiteralPath "$bucket\bucket\app.json" -Value '{}'
}

if ($args[0] -eq 'bucket' -and $args[1] -eq 'rm') {
    $bucket = "$root\buckets\$($args[2])"
    if (-not (Test-Path -LiteralPath $bucket)) { exit 1 }
    # The real one removes with -ErrorAction Stop, so a locked file throws.
    if ($fail -contains "rm:$($args[2])") { throw "cannot remove $($args[2])" }
    Remove-Item -LiteralPath $bucket -Recurse -Force
}
exit 0
