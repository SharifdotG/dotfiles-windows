<#
.SYNOPSIS
    Shrinks Docker Desktop's data disk (docker_data.vhdx) after a prune.

.DESCRIPTION
    docker_data.vhdx grows with every image and build and never gives the space back on its own.
    Docker Desktop 4.95 has its own VHDX compaction disabled ("temporarily, to improve stability"
    in the release notes), and .wslconfig's sparseVhd doesn't reach Docker's disks. A prune frees
    the space inside the disk; this script hands it back to D:.

    It stops Docker Desktop and shuts WSL down, then runs diskpart's `compact vdisk` on the file.
    Images, containers and volumes are untouched. diskpart needs admin, so the script relaunches
    itself elevated for that part only; the admin window closes by itself when it's done, and this
    window prints what it did (also appended to -LogPath).

    Stopping Docker that way can strand its secrets-engine socket, which crashes the next start,
    so the script then moves that folder aside from this window, if there is one. "No folder" is
    the normal result.

    Start Docker Desktop from the Start menu or Explorer, not from a shell inside a packaged app.
    The Claude desktop app is one: anything its shell starts gets a private copy of AppData, so a
    Docker Desktop launched that way kept its secrets folder where nothing else could see it -
    the stale-socket crashes of November and December 2026 all came from that, and so did this
    script's "no folder" reports at the time. `explorer.exe "<path to Docker Desktop.exe>"` hands
    the launch to the real session.

    Prune first, or there is nothing to give back: `dprune` (the PowerShell profile), or
    `docker builder prune -af` for the build cache, which is usually the bulk of it. Measured
    2026-10-20: a 22.7 GB build cache pruned, then this took the file from 41.2 GB to 23.2 GB.

.PARAMETER Path
    The disk to compact. Defaults to where SETUP stage 3 puts it.

.PARAMETER LogPath
    Where each run's output is appended. Defaults to next to Docker's disk on D:.
#>

[CmdletBinding()]
param(
    [string]$Path = 'D:\Docker\DockerDesktopWSL\disk\docker_data.vhdx',
    [string]$LogPath = 'D:\Docker\compact-docker.log',
    # Set by the script itself when it relaunches elevated: compact only, then exit.
    [switch]$Elevated
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Info($msg) { Write-Host "[-] $msg" -ForegroundColor Cyan }
function Write-Success($msg) { Write-Host "[+] $msg" -ForegroundColor Green }

# Killing Docker leaves its secrets engine's AF_UNIX socket behind, and Windows can't open or
# delete that file afterwards. On the next start Docker fails to rename it and crashes with
# "initializing Secrets Engine ... The file cannot be accessed by the system". Renaming the folder
# around it still works, and Docker creates a fresh one. The folder is moved whenever it exists,
# without testing for engine.sock first; a fresh folder costs Docker nothing. Retries cover
# anything that still holds it for a few seconds.
function Move-SecretsFolder {
    $secrets = Join-Path $env:LOCALAPPDATA 'docker-secrets-engine'
    if (-not (Test-Path -LiteralPath $secrets -PathType Container)) {
        Write-Info "No secrets-engine folder at $secrets; nothing to move"
        return
    }
    $stale = 'docker-secrets-engine.stale-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    for ($try = 1; $try -le 5; $try++) {
        try {
            Rename-Item -LiteralPath $secrets -NewName $stale
            Write-Info "Moved Docker's secrets-engine folder aside ($stale)"
            return
        } catch {
            if ($try -lt 5) { Start-Sleep -Seconds 3; continue }
            Write-Warning ("Couldn't move $secrets aside: $($_.Exception.Message) " +
                'Rename that folder before starting Docker, or it crashes on start.')
        }
    }
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    # Remember where the log ends, so only this run's lines are shown afterwards.
    $seen = if (Test-Path -LiteralPath $LogPath) { @(Get-Content -LiteralPath $LogPath).Count } else { 0 }

    Write-Info 'diskpart needs admin - relaunching elevated (the admin window closes by itself)'
    try {
        $child = Start-Process pwsh -Verb RunAs -Wait -PassThru -ArgumentList @(
            '-NoProfile', '-File', "`"$PSCommandPath`"", '-Path', "`"$Path`"",
            '-LogPath', "`"$LogPath`"", '-Elevated')
    } catch {
        Write-Warning "The admin prompt was declined or failed ($($_.Exception.Message)). Nothing was changed."
        return
    }

    # The admin window's own output, from the log. Transcript headers are left out.
    $lines = @()
    if (Test-Path -LiteralPath $LogPath) {
        $lines = @(Get-Content -LiteralPath $LogPath | Select-Object -Skip $seen |
            Where-Object { $_ -match '^(\[|DiskPart|WARNING|diskpart|No disk)' })
        $lines | ForEach-Object { Write-Host "    $_" }
    }
    # ExitCode can come back empty for an elevated child; the log's [!] line is the backstop.
    $failed = ($null -ne $child.ExitCode -and $child.ExitCode -ne 0) -or ($lines -match '^\[!\]')
    if (-not $lines) { Write-Warning "Nothing from the admin part reached $LogPath." }
    if ($failed) {
        Write-Warning "The admin part failed (exit $($child.ExitCode)); see $LogPath. The secrets folder was left alone."
        return
    }

    # Only move the folder while Docker is stopped; a running Docker is using it.
    if (Get-Process 'Docker Desktop', 'com.docker.backend' -ErrorAction SilentlyContinue) {
        Write-Info 'Docker is running again already, so its secrets folder is in use; left alone'
    } else {
        Move-SecretsFolder
    }
    Write-Info 'Start Docker Desktop again when you need it'
    return
}

# Elevated from here on. The log keeps what this window said.
Start-Transcript -LiteralPath $LogPath -Append | Out-Null
try {
    if (-not (Test-Path -LiteralPath $Path)) { throw "No disk at $Path" }
    $gb = 1GB
    $before = (Get-Item -LiteralPath $Path).Length

    # The VHDX can't be attached while the VM has it open. Docker Desktop restarts the VM if only
    # WSL is shut down, so the app goes first.
    Write-Info 'Stopping Docker Desktop and WSL'
    Get-Process 'Docker Desktop', 'com.docker.backend', 'com.docker.build' -ErrorAction SilentlyContinue |
        Stop-Process -Force
    Get-Process 'Docker Desktop', 'com.docker.backend' -ErrorAction SilentlyContinue | Wait-Process -Timeout 30
    wsl --shutdown

    # Read-only attach is enough for compact, and can't change what's inside the disk.
    Write-Info 'Compacting (a few minutes)'
    $script = New-TemporaryFile
    try {
        @"
select vdisk file="$Path"
attach vdisk readonly
compact vdisk
detach vdisk
"@ | Set-Content -LiteralPath $script -Encoding ascii
        diskpart /s $script | Where-Object { $_ -match 'successfully|error' }
        if ($LASTEXITCODE -ne 0) { throw "diskpart exited with $LASTEXITCODE" }
    } finally {
        Remove-Item -LiteralPath $script -Force
    }

    $after = (Get-Item -LiteralPath $Path).Length
    Write-Success ('{0:N1} GB -> {1:N1} GB, {2:N1} GB back on {3}' -f
        ($before / $gb), ($after / $gb), (($before - $after) / $gb), (Split-Path -Qualifier $Path))

    # Run directly from an admin shell (not via the relaunch), nothing else will move the folder,
    # so try here.
    if (-not $Elevated) { Move-SecretsFolder }
} catch {
    Write-Host "[!] $($_.Exception.Message)" -ForegroundColor Red
    Stop-Transcript | Out-Null
    exit 1
}
Stop-Transcript | Out-Null
