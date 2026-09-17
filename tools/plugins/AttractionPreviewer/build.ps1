# Build the Attraction Previewer plugin straight into the local Studio plugins folder.
#
# The plugin is a Script + a Modules folder of ModuleScripts, so it cannot be installed as a
# loose .luau file the way the old single-file version was — it has to be a model. Rojo turns
# src/ into exactly that shape (init.server.luau becomes the Script, siblings become children).
#
# Usage:  powershell -ExecutionPolicy Bypass -File tools\AttractionPreviewer\build.ps1
#
# Restart Studio (or right-click the plugin > Reload) after building to pick up the new code.

$ErrorActionPreference = 'Stop'

$here    = Split-Path -Parent $MyInvocation.MyCommand.Path
$project = Join-Path $here 'plugin.project.json'
$out     = Join-Path $env:LOCALAPPDATA 'Roblox\Plugins\AttractionPreviewer.rbxmx'

# Aftman's shim refuses to run rojo unless an aftman.toml lists it, and this project's does
# not — so call the managed binary directly rather than adding a toolchain entry for a
# dev-only plugin build.
$rojo = Get-ChildItem (Join-Path $env:USERPROFILE '.aftman\tool-storage\rojo-rbx\rojo') -Filter 'rojo.exe' -Recurse |
    Select-Object -First 1 -ExpandProperty FullName
if (-not $rojo) { throw 'rojo.exe not found under ~/.aftman/tool-storage/rojo-rbx/rojo' }

# The old single-file install would shadow this one with stale code if both are present.
$legacy = Join-Path $env:LOCALAPPDATA 'Roblox\Plugins\AttractionPreviewer.luau'
if (Test-Path $legacy) {
    Write-Host "Removing stale single-file install: $legacy" -ForegroundColor Yellow
    Remove-Item $legacy -Force
}

& $rojo build $project -o $out
if ($LASTEXITCODE -ne 0) { throw "rojo build failed ($LASTEXITCODE)" }

Write-Host "Built -> $out" -ForegroundColor Green
Write-Host 'Restart Studio to load it.' -ForegroundColor Cyan
