<#
.SYNOPSIS
    Writes src\NopCommerce.Dev.slnf - a solution filter holding the nopCommerce core
    projects plus only the plugins you name, so C# Dev Kit loads a handful of projects
    instead of every plugin in NopCommerce.sln.

.DESCRIPTION
    Installed into <checkout>\.vscode\ by the dotfiles install.ps1
    (config\shared\nopcommerce\vscode\). See docs\NOPCOMMERCE.md, "Full solution or a
    filter".

    Plugins the chosen ones reference (<ProjectReference> into src\Plugins, followed
    transitively) are added automatically, so a shared "core" plugin that most others
    build against never has to be named.

    The filter is per machine and per task, so the script also lists it in the
    checkout's .git\info\exclude - a local ignore that is never committed.

    To use the filter, point dotnet.defaultSolution in .vscode\settings.json at
    src/NopCommerce.Dev.slnf and reload the window. The Build, Rebuild and Clean tasks
    read that same setting.

.PARAMETER Plugins
    Folder-name patterns under src\Plugins, matched as *<pattern>*.

.PARAMETER Theme
    Reads src\Presentation\Nop.Web\App_Data\plugins_<Theme>.json - a plugins.json-shaped
    list of SystemNames - and adds each plugin's project, matched through its plugin.json.

.EXAMPLE
    .\.vscode\New-DevSlnf.ps1                               # core only
.EXAMPLE
    .\.vscode\New-DevSlnf.ps1 -Plugins Payments.Manual,FixedByWeightByTotal
.EXAMPLE
    .\.vscode\New-DevSlnf.ps1 -Theme myTheme                # everything App_Data\plugins_myTheme.json lists
#>
param(
    [string[]]$Plugins = @(),
    [string]$Theme
)

$ErrorActionPreference = 'Stop'
$root       = Split-Path $PSScriptRoot -Parent
$src        = Join-Path $root 'src'
$pluginsDir = Join-Path $src 'Plugins'
$folders    = Get-ChildItem $pluginsDir -Directory

# The web app and the libraries it references. Every nopCommerce release has these five.
$projects = [System.Collections.Generic.List[string]]@(
    'Libraries\Nop.Core\Nop.Core.csproj',
    'Libraries\Nop.Data\Nop.Data.csproj',
    'Libraries\Nop.Services\Nop.Services.csproj',
    'Presentation\Nop.Web.Framework\Nop.Web.Framework.csproj',
    'Presentation\Nop.Web\Nop.Web.csproj'
)

$selected = [System.Collections.Generic.List[System.IO.DirectoryInfo]]::new()
foreach ($pattern in $Plugins) {
    $match = @($folders | Where-Object { $_.Name -like "*$pattern*" })
    if (-not $match) { Write-Warning "No plugin folder matches '$pattern'" }
    $match | ForEach-Object { $selected.Add($_) }
}

if ($Theme) {
    # The list holds SystemNames, which need not match folder names - map them
    # through each plugin's own plugin.json.
    $listFile = Join-Path $src "Presentation\Nop.Web\App_Data\plugins_$Theme.json"
    $systemNames = (Get-Content $listFile -Raw | ConvertFrom-Json).InstalledPlugins.SystemName
    $bySystemName = @{}
    foreach ($folder in $folders) {
        $manifest = Join-Path $folder.FullName 'plugin.json'
        if (Test-Path $manifest) { $bySystemName[(Get-Content $manifest -Raw | ConvertFrom-Json).SystemName] = $folder }
    }
    foreach ($name in $systemNames) {
        if ($bySystemName.ContainsKey($name)) { $selected.Add($bySystemName[$name]) }
        else { Write-Warning "No plugin folder has SystemName '$name'" }
    }
}

# Breadth-first over <ProjectReference>s that point into src\Plugins.
$queue = [System.Collections.Generic.Queue[string]]::new()
foreach ($folder in $selected) {
    $csproj = Get-ChildItem $folder.FullName -Filter *.csproj | Select-Object -First 1
    if ($csproj) { $queue.Enqueue($csproj.FullName) }
}
$seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
while ($queue.Count) {
    $csproj = $queue.Dequeue()
    if (-not $seen.Add($csproj)) { continue }
    $relative = [System.IO.Path]::GetRelativePath($src, $csproj)
    if (-not $projects.Contains($relative)) { $projects.Add($relative) }

    foreach ($reference in ([xml](Get-Content $csproj -Raw)).SelectNodes('//ProjectReference')) {
        $target = [System.IO.Path]::GetFullPath((Join-Path (Split-Path $csproj) $reference.Include))
        if ($target.StartsWith($pluginsDir, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path $target)) {
            $queue.Enqueue($target)
        }
    }
}

$out = Join-Path $src 'NopCommerce.Dev.slnf'
[ordered]@{ solution = [ordered]@{ path = 'NopCommerce.sln'; projects = $projects } } |
    ConvertTo-Json -Depth 4 | Set-Content $out -Encoding utf8

# Keep the filter out of `git status` without touching the shared .gitignore.
$exclude = git -C $root rev-parse --git-path info/exclude 2>$null
if ($LASTEXITCODE -eq 0 -and $exclude) {
    if (-not [System.IO.Path]::IsPathRooted($exclude)) { $exclude = Join-Path $root $exclude }
    $entry = 'src/NopCommerce.Dev.slnf'
    if (-not ((Test-Path $exclude) -and (Select-String -Path $exclude -SimpleMatch $entry -Quiet))) {
        Add-Content $exclude "`n# personal solution filter (.vscode\New-DevSlnf.ps1)`n$entry"
    }
}

"Wrote $out ($($projects.Count) projects):"
$projects | ForEach-Object { "  $_" }
"To use it: set dotnet.defaultSolution to src/NopCommerce.Dev.slnf in .vscode\settings.json, then"
"Ctrl+Shift+P > 'Developer: Reload Window'."
