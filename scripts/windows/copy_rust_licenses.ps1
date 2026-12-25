# Copies the licence files of every crate linked into the Windows app.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\windows\copy_rust_licenses.ps1 -OutDir <dir>
param([Parameter(Mandatory)][string]$OutDir)
$ErrorActionPreference = 'Stop'

$manifest = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Sources\Windows\Cargo.toml'
$cargo = Get-Command cargo.exe -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
if (-not $cargo) { $cargo = Join-Path $env:USERPROFILE '.cargo\bin\cargo.exe' }

$lines = & $cargo tree --manifest-path $manifest --locked -p messenger-app -e normal --prefix none -f '{p}|{l}|{r}'
if ($LASTEXITCODE -ne 0) { throw 'cargo tree failed' }
$registry = Join-Path $env:USERPROFILE '.cargo\registry\src'
if ($env:CARGO_HOME) { $registry = Join-Path $env:CARGO_HOME 'registry\src' }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$inventory = [ordered]@{}
$missing = @()
foreach ($line in ($lines | Sort-Object -Unique)) {
    $package, $license, $repository = ($line -replace ' \(\*\)$', '') -split '\|'
    if ($package -match '^messenger-' -or $package -notmatch '^(\S+) v(\S+)') { continue }
    $id = "$($Matches[1])-$($Matches[2])"
    if ($inventory.Contains($id)) { continue }
    $source = Get-Item (Join-Path $registry "*\$id") | Select-Object -First 1
    if (-not $source) { throw "The source of $id is not in $registry" }
    $files = @(Get-ChildItem $source.FullName | Where-Object { $_.Name -match '^(licen[cs]e|copying|notice|copyright|unlicense)' })
    if ($files) {
        $target = New-Item -ItemType Directory -Force -Path (Join-Path $OutDir $id)
        $files | Copy-Item -Destination $target -Recurse -Force
    } else {
        $missing += "$id ($license)"
    }
    $inventory[$id] = "$id | $license | $repository | $($files.Name -join ', ')"
}
@('Crate | Licence | Source | Licence files') + $inventory.Values | Out-File -Encoding utf8 (Join-Path $OutDir 'inventory.txt')
# Crate files can be dated 1970, which zip archives cannot store.
Get-ChildItem $OutDir -Recurse -File | ForEach-Object { $_.IsReadOnly = $false; $_.LastWriteTime = Get-Date }
Write-Host "Rust licences: $($inventory.Count) crates, $($missing.Count) without a licence file"
$missing | ForEach-Object { Write-Host "  $_" }
