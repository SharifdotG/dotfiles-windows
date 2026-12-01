<#
.SYNOPSIS
    Shrinks Docker Desktop's data disk (docker_data.vhdx) after a prune.

.DESCRIPTION
    docker_data.vhdx grows with every image and build and never gives the space back on its own.
    Docker Desktop 4.95 has its own VHDX compaction disabled ("temporarily, to improve stability"
    in the release notes), and .wslconfig's sparseVhd doesn't reach Docker's disks. A prune frees
    the space inside the disk; this script hands it back to D:.

    It stops Docker Desktop and shuts WSL down, then runs diskpart's `compact vdisk` on the file.
    Images, containers and volumes are untouched. Needs admin; it relaunches itself elevated.
    Stopping Docker that way strands its secrets-engine socket, which crashes the next start,
    so the script moves that folder aside once the compact is done.

    Prune first, or there is nothing to give back: `dprune` (the PowerShell profile), or
    `docker builder prune -af` for the build cache, which is usually the bulk of it. Measured
    2026-10-20: a 22.7 GB build cache pruned, then this took the file from 41.2 GB to 23.2 GB.

.PARAMETER Path
    The disk to compact. Defaults to where SETUP stage 3 puts it.
#>

[CmdletBinding()]
param(
    [string]$Path = 'D:\Docker\DockerDesktopWSL\disk\docker_data.vhdx'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Info($msg) { Write-Host "[-] $msg" -ForegroundColor Cyan }
function Write-Success($msg) { Write-Host "[+] $msg" -ForegroundColor Green }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Info 'diskpart needs admin - relaunching elevated'
    Start-Process pwsh -Verb RunAs -Wait -ArgumentList @(
        '-NoProfile', '-NoExit', '-File', "`"$PSCommandPath`"", '-Path', "`"$Path`"")
    return
}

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

# Killing Docker leaves its secrets engine's AF_UNIX socket behind, and Windows can't open or
# delete that file afterwards. On the next start Docker fails to rename it and crashes with
# "initializing Secrets Engine ... The file cannot be accessed by the system". Renaming the
# folder around it still works, and Docker creates a fresh one. This runs after the compact,
# not straight after the kill: on 2026-12-01 a rename at that point left the socket in place,
# most likely because part of Docker still held the folder. Minutes later nothing does, and the
# retries cover anything slower still.
$secrets = Join-Path $env:LOCALAPPDATA 'docker-secrets-engine'
if (Test-Path -LiteralPath (Join-Path $secrets 'engine.sock')) {
    $stale = 'docker-secrets-engine.stale-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    for ($try = 1; $try -le 5; $try++) {
        try {
            Rename-Item -LiteralPath $secrets -NewName $stale
            Write-Info "Moved Docker's stale secrets socket aside ($stale)"
            break
        } catch {
            if ($try -lt 5) { Start-Sleep -Seconds 3; continue }
            # Not worth failing over: the compact is done, and the fix by hand is this rename.
            Write-Warning ("Couldn't move $secrets aside: $($_.Exception.Message) " +
                "Rename that folder before starting Docker, or it crashes on start.")
        }
    }
}

$after = (Get-Item -LiteralPath $Path).Length
Write-Success ('{0:N1} GB -> {1:N1} GB, {2:N1} GB back on {3}' -f
    ($before / $gb), ($after / $gb), (($before - $after) / $gb), (Split-Path -Qualifier $Path))
Write-Info 'Start Docker Desktop again when you need it'
