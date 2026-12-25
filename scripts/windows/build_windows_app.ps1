# Builds the Windows app and assembles build\windows\Messenger plus a portable zip.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\windows\build_windows_app.ps1 [-Toolchain msvc|gnu] [-SkipSource]
#
# msvc needs Visual Studio Build Tools and the Windows SDK. gnu needs only WinLibs GCC, and is used
# automatically when Visual Studio isn't installed.
param(
    [ValidateSet('auto', 'msvc', 'gnu')][string]$Toolchain = 'auto',
    # Leaves out licences and the source archive. For local builds only: releases must include both.
    [switch]$SkipSource
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$out = Join-Path $root 'build\windows'
$app = Join-Path $out 'Messenger'
$workspace = Join-Path $root 'Sources\Windows'

function Invoke-Tool([string]$Exe, [string[]]$Arguments) {
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Exe failed with exit code $LASTEXITCODE" }
}

if ($Toolchain -eq 'auto') {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $vs = if (Test-Path $vswhere) { & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath }
    $Toolchain = if ($vs) { 'msvc' } else { 'gnu' }
}
Write-Host "==> Toolchain: $Toolchain"

$cargo = Get-Command cargo.exe -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
if (-not $cargo) { $cargo = Join-Path $env:USERPROFILE '.cargo\bin\cargo.exe' }
if (-not (Test-Path $cargo)) { throw 'Rust is not installed. See https://rustup.rs' }

$running = Get-Process -Name Messenger, MessengerBackend -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($app, [StringComparison]::OrdinalIgnoreCase) }
if ($running) { throw "Quit Messenger first: it is running from $app" }

Write-Host '==> Building the backend'
if (Test-Path $app) { Remove-Item -Recurse -Force $app }
New-Item -ItemType Directory -Force -Path $app | Out-Null
& (Join-Path $PSScriptRoot 'build_backend_windows.ps1') -OutDir $app

$saved = @{ PATH = $env:PATH; RUSTUP_TOOLCHAIN = $env:RUSTUP_TOOLCHAIN; GPUI_FXC_PATH = $env:GPUI_FXC_PATH }
Push-Location $workspace
try {
    $env:RUSTUP_TOOLCHAIN = "stable-x86_64-pc-windows-$Toolchain"
    if ($Toolchain -eq 'gnu') {
        $gcc = Get-Command gcc.exe -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
        if (-not $gcc) {
            $gcc = Get-Item (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages\BrechtSanders.WinLibs*\mingw64\bin\gcc.exe') -ErrorAction SilentlyContinue |
                Select-Object -First 1 -ExpandProperty FullName
        }
        if (-not $gcc) { throw 'GCC not found. Run: winget install BrechtSanders.WinLibs.POSIX.UCRT' }
        $env:PATH = (Split-Path -Parent $gcc) + ';' + $env:PATH
        if (-not $env:GPUI_FXC_PATH) {
            Write-Host '==> Building the shader compiler shim (no Windows SDK needed)'
            $env:GPUI_FXC_PATH = Join-Path $out 'fxc.exe'
            Invoke-Tool $gcc @('-O2', '-s', '-static', '-o', $env:GPUI_FXC_PATH, (Join-Path $workspace 'tools\fxc-shim.c'), '-ld3dcompiler')
        }
    }
    Write-Host '==> Building the app'
    Invoke-Tool $cargo @('build', '--release', '--locked', '-p', 'messenger-app')
} finally {
    Pop-Location
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
}

$release = Join-Path $workspace 'target\release'
Copy-Item (Join-Path $release 'Messenger.exe') $app
if ($Toolchain -eq 'gnu') {
    # MSVC links the WebView2 loader statically; the GNU target loads this DLL at run time.
    $loader = Get-ChildItem (Join-Path $release 'build') -Recurse -Filter WebView2Loader.dll |
        Where-Object { $_.FullName -match '\\x64\\' } | Select-Object -First 1
    if (-not $loader) { throw 'WebView2Loader.dll was not found in the build output' }
    Copy-Item $loader.FullName $app
}

if (-not $SkipSource) {
    $git = Get-Command git.exe | Select-Object -First 1 -ExpandProperty Source
    # git.exe is in cmd, bin or mingw64\bin of the Git folder.
    $folder = Split-Path -Parent $git
    while ($folder -and -not (Test-Path (Join-Path $folder 'bin\bash.exe'))) { $folder = Split-Path -Parent $folder }
    $bash = if ($folder) { Join-Path $folder 'bin\bash.exe' }
    if (-not $bash) { throw 'Git Bash is required to collect licences (or pass -SkipSource)' }
    $env:PATH = (Join-Path $env:USERPROFILE 'sdk\go1.26.12\go\bin') + ';' + $env:PATH
    try {
        Write-Host '==> Collecting licences and corresponding source'
        $licenses = (Join-Path $app 'ThirdPartyLicenses') -replace '\\', '/'
        Invoke-Tool $bash @(((Join-Path $root 'scripts\licensing\copy-go-licenses.sh') -replace '\\', '/'), $licenses)
        & (Join-Path $PSScriptRoot 'copy_rust_licenses.ps1') -OutDir (Join-Path $app 'ThirdPartyLicenses\Rust')
        Invoke-Tool $bash @(((Join-Path $root 'scripts\licensing\package-corresponding-source.sh') -replace '\\', '/'), ($app -replace '\\', '/'))
    } finally {
        $env:PATH = $saved.PATH
    }
}

$zip = Join-Path $out 'Messenger-windows-x64.zip'
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path $app -DestinationPath $zip
Write-Host "Done: $app"
Write-Host "      $zip"
