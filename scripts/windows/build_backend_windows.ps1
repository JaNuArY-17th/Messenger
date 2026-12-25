# Builds the local backend (MessengerBackend.exe) for Windows.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\windows\build_backend_windows.ps1 [-OutDir <dir>]
param(
    [string]$OutDir
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $OutDir) { $OutDir = Join-Path $root 'build\windows' }
$OutDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)

function Find-Tool([string]$Name, [string[]]$Fallbacks) {
    $command = Get-Command "$Name.exe" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    $found = Get-Item -Path $Fallbacks -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($found) { return $found.FullName }
    throw "$Name.exe was not found on PATH or in: $($Fallbacks -join ', ')"
}

$go = Find-Tool 'go' @((Join-Path $env:USERPROFILE 'sdk\go*\go\bin\go.exe'), (Join-Path $env:ProgramFiles 'Go\bin\go.exe'))
$gcc = Find-Tool 'gcc' @((Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages\BrechtSanders.WinLibs*\mingw64\bin\gcc.exe'))

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$output = Join-Path $OutDir 'MessengerBackend.exe'

$saved = @{}
foreach ($name in 'PATH', 'CGO_ENABLED', 'GOEXPERIMENT', 'GOOS', 'GOARCH', 'CC') {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
}
Push-Location (Join-Path $root 'Backend')
try {
    $env:PATH = (Split-Path -Parent $gcc) + ';' + $env:PATH
    $env:CGO_ENABLED = '1'
    if (-not $env:GOEXPERIMENT) { $env:GOEXPERIMENT = 'jsonv2' }
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CC = 'gcc'
    Write-Host "Building $output"
    & $go build -tags sqlite_fts5 -trimpath '-ldflags=-s -w -extldflags=-static' -o $output .
    if ($LASTEXITCODE -ne 0) { throw "go build failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
}
Write-Host "Built $output"
