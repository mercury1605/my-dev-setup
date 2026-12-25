# New or borrowed machine, pasted into an open terminal:
#   irm https://raw.githubusercontent.com/mercury1605/my-dev-setup/master/bootstrap.ps1 | iex
# That terminal runs this text itself, so there is no exit here: it would close the window.
& {
    $ErrorActionPreference = 'Stop'

    # Checked first: nothing is installed when this folder cannot be used.
    $repo = "$env:USERPROFILE\my-dev-setup"
    if ((Test-Path -LiteralPath $repo) -and -not (Test-Path -LiteralPath "$repo\windows\setup.ps1")) {
        throw "$repo has no windows\setup.ps1. Move that folder away and run this again."
    }

    # For this terminal only: scoop and setup.ps1 are scripts.
    try { Set-ExecutionPolicy Bypass -Scope Process -Force }
    catch { Write-Warning "Could not allow scripts in this terminal: $($_.Exception.Message)" }

    # The Scoop steps repeat Install-Scoop of windows\lib.ps1; keep the two in step.
    $root = if ($env:SCOOP) { $env:SCOOP } else { "$env:USERPROFILE\scoop" }
    if (($env:PATH -split ';') -notcontains "$root\shims") { $env:PATH += ";$root\shims" }
    if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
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

    # scoop and git write to stderr on success too; that must not stop this script.
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Host 'Installing Git...'
        & { $ErrorActionPreference = 'Continue'; scoop install main/git | Out-Host }
        if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw "Git is required, and 'scoop install main/git' did not install it" }
    }
    # An existing folder is used as it is, without git pull.
    if (-not (Test-Path -LiteralPath $repo)) {
        $url = 'https://github.com/mercury1605/my-dev-setup.git'
        & { $ErrorActionPreference = 'Continue'; git clone $url $repo }
        if ($LASTEXITCODE -ne 0) { throw "git clone $url exited with $LASTEXITCODE" }
    }

    # In this process, not a child one.
    & "$repo\windows\setup.ps1"
    if ($LASTEXITCODE -ne 0) { throw 'Setup finished with failures, see the summary above' }
}
