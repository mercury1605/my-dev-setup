# Installs the extensions of vscode/extensions.txt and emits one result per extension.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"

$code = (Get-Command code -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $code) { $code = "$(Get-ScoopRoot)\apps\vscode\current\bin\code.cmd" }
if (-not (Test-Path -LiteralPath $code)) {
    New-Result -Name code -Status Failed -Detail 'The code command was not found. If VS Code is installed, add its bin folder to PATH and run setup again'
    exit 1
}

$present = @(& $code --list-extensions)
# Without the list, installed extensions cannot be told from missing ones.
if ($LASTEXITCODE -ne 0) {
    New-Result -Name code -Status Failed -Detail "code --list-extensions exited with $LASTEXITCODE, so no extension was installed"
    exit 1
}
$failed = $false
foreach ($id in Get-Content -LiteralPath "$(Split-Path $PSScriptRoot)\vscode\extensions.txt" | Where-Object { $_.Trim() }) {
    $id = $id.Trim()
    # -contains ignores case, as VS Code does with ids.
    if ($present -contains $id) { New-Result -Name $id -Status Present; continue }
    Write-Host "Installing extension $id..."
    & $code --install-extension $id | Out-Host
    if ($LASTEXITCODE -eq 0) {
        $detail = ''
        try { Save-InstalledExtension $id }
        catch { $detail = "restore.ps1 will not list it: $($_.Exception.Message)" }
        New-Result -Name $id -Status Installed -Detail $detail
        continue
    }
    $failed = $true
    New-Result -Name $id -Status Failed -Detail "code --install-extension exited with $LASTEXITCODE"
}
exit [int]$failed
