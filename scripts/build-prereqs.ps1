<#
.SYNOPSIS
  Checks (and installs what is missing of) everything needed to build vodka.exe on Windows,
  then optionally clones the panel-position branch and builds it like the official release.

.DESCRIPTION
  Prerequisites (from README / scripts/build-release.ps1):
    - Git
    - Rust via rustup, with the toolchain pinned in rust-toolchain.toml (1.98.1, x86_64-pc-windows-msvc)
    - Visual Studio 2022 Build Tools with the C++ x64 tools (VCTools workload) and a Windows SDK
    - dxc.exe (DirectX Shader Compiler; ships in the Windows SDK: Windows Kits\10\bin\<ver>\x64\dxc.exe)
  Installs go through winget. Installing Build Tools / the SDK needs administrator rights: the
  script relaunches itself elevated (UAC prompt) only when one of those is missing.

.PARAMETER Build
  After the checks, clone (or update) the branch into -Dir and build vodka.exe.

.PARAMETER CheckOnly
  Report only; install nothing.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\build-prereqs.ps1            # check + install
  powershell -ExecutionPolicy Bypass -File .\build-prereqs.ps1 -Build     # ... then build
  powershell -ExecutionPolicy Bypass -File .\build-prereqs.ps1 -CheckOnly # report only
#>
param(
    [switch]$Build,
    [switch]$CheckOnly,
    [string]$Dir = 'C:\build\vodka',
    [string]$Repo = 'https://github.com/mhollier117/vodka.git',
    [string]$Branch = 'panel-position',
    [string]$Toolchain = '1.98.1',
    [string]$BuildId = 'eeb86aeed707-20261214133316'
)
$ErrorActionPreference = 'Stop'

function Refresh-Path {
    $m = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $u = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = "$m;$u;$env:USERPROFILE\.cargo\bin"
}
function Is-Admin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Winget-Install([string]$Id, [string[]]$Extra = @()) {
    Write-Host "  installing $Id via winget..." -ForegroundColor Cyan
    $args_ = @('install', '--id', $Id, '-e', '--source', 'winget', '--accept-package-agreements', '--accept-source-agreements') + $Extra
    & winget @args_
    # 0 = ok; -1978335189 (0x8A15002B) = already installed / no applicable upgrade
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) { throw "winget install $Id failed (exit $LASTEXITCODE)" }
    Refresh-Path
}

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
function Find-VcTools {
    if (-not (Test-Path $vswhere)) { return $null }
    $p = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($p) { return $p } else { return $null }
}
function Find-BuildToolsInstall {
    if (-not (Test-Path $vswhere)) { return $null }
    $p = & $vswhere -latest -products Microsoft.VisualStudio.Product.BuildTools -property installationPath
    if ($p) { return $p } else { return $null }
}
function Find-Dxc {
    $kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    if (-not (Test-Path $kits)) { return $null }
    $hit = Get-ChildItem $kits -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
        Sort-Object { [version]$_.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName 'x64\dxc.exe' } |
        Where-Object { Test-Path $_ } | Select-Object -First 1
    return $hit
}
function Status {
    Refresh-Path
    [ordered]@{
        winget   = [bool](Get-Command winget -ErrorAction SilentlyContinue)
        git      = [bool](Get-Command git -ErrorAction SilentlyContinue)
        rustup   = [bool](Get-Command rustup -ErrorAction SilentlyContinue)
        vctools  = Find-VcTools
        dxc      = Find-Dxc
    }
}
function Show($s) {
    $row = { param($n, $ok, $d) Write-Host ("  {0,-26} {1,-8} {2}" -f $n, $(if ($ok) { 'OK' } else { 'MISSING' }), $d) -ForegroundColor $(if ($ok) { 'Green' } else { 'Yellow' }) }
    & $row 'winget' $s.winget ''
    & $row 'Git' $s.git $(if ($s.git) { (git --version) } else { '' })
    & $row 'Rust (rustup)' $s.rustup $(if ($s.rustup) { (rustup --version 2>$null | Select-Object -First 1) } else { '' })
    & $row 'VS Build Tools C++ x64' ([bool]$s.vctools) $s.vctools
    & $row 'dxc (Windows SDK)' ([bool]$s.dxc) $s.dxc
}

Write-Host "`nvodka build prerequisites" -ForegroundColor White
$s = Status
Show $s
if (-not $s.winget) { throw 'winget is missing: install "App Installer" from the Microsoft Store, then rerun.' }

$needAdmin = (-not $s.vctools) -or (-not $s.dxc)
if (-not $CheckOnly) {
    if ($needAdmin -and -not (Is-Admin)) {
        Write-Host "`nVisual Studio Build Tools / Windows SDK need administrator rights: relaunching elevated (approve the UAC prompt)..." -ForegroundColor Cyan
        $relaunch = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
        foreach ($k in $PSBoundParameters.Keys) { $v = $PSBoundParameters[$k]; if ($v -is [switch]) { if ($v) { $relaunch += "-$k" } } else { $relaunch += "-$k"; $relaunch += "`"$v`"" } }
        $p = Start-Process powershell.exe -Verb RunAs -ArgumentList $relaunch -Wait -PassThru
        exit $p.ExitCode
    }
    if (-not $s.git) { Winget-Install 'Git.Git' }
    if (-not $s.rustup) { Winget-Install 'Rustlang.Rustup' }
    if (-not $s.vctools) {
        $bt = Find-BuildToolsInstall
        if ($bt) {
            Write-Host "  Build Tools present without the C++ workload: adding it..." -ForegroundColor Cyan
            $installer = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
            $p = Start-Process $installer -ArgumentList @('modify', '--installPath', "`"$bt`"", '--add', 'Microsoft.VisualStudio.Workload.VCTools', '--includeRecommended', '--quiet', '--norestart') -Wait -PassThru
            if ($p.ExitCode -notin 0, 3010) { throw "Visual Studio Installer modify failed (exit $($p.ExitCode))" }
        } else {
            Winget-Install 'Microsoft.VisualStudio.2022.BuildTools' @('--override', '--quiet --wait --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended')
        }
    }
    if (-not (Find-Dxc)) { Winget-Install 'Microsoft.WindowsSDK.10.0.26100' }

    Refresh-Path
    if (Get-Command rustup -ErrorAction SilentlyContinue) {
        Write-Host "  ensuring Rust $Toolchain (x86_64-pc-windows-msvc)..." -ForegroundColor Cyan
        rustup toolchain install $Toolchain --profile minimal --target x86_64-pc-windows-msvc
        if ($LASTEXITCODE -ne 0) { throw "rustup toolchain install $Toolchain failed" }
    }
}

Write-Host "`nafter setup:" -ForegroundColor White
$s = Status
Show $s
$tc = if ($s.rustup) { (rustup toolchain list 2>$null) -match [regex]::Escape($Toolchain) } else { $null }
Write-Host ("  {0,-26} {1,-8}" -f "Rust toolchain $Toolchain", $(if ($tc) { 'OK' } else { 'MISSING' })) -ForegroundColor $(if ($tc) { 'Green' } else { 'Yellow' })
$ready = $s.git -and $s.rustup -and $s.vctools -and $s.dxc -and $tc
if (-not $ready) {
    if ($CheckOnly) { Write-Host "`nSome prerequisites are missing (rerun without -CheckOnly to install)." -ForegroundColor Yellow; exit 1 }
    Write-Host "`nSome prerequisites are still missing. If an installer just finished, open a NEW PowerShell window and rerun this script." -ForegroundColor Yellow
    exit 1
}
Write-Host "`nAll prerequisites present." -ForegroundColor Green
if (-not $Build) { Write-Host "Rerun with -Build to clone $Branch and build vodka.exe."; exit 0 }

# ---- build (same settings as scripts/build-release.ps1 uses for vodka.exe) ----
if (Test-Path (Join-Path $Dir '.git')) {
    Write-Host "`nupdating $Dir..." -ForegroundColor Cyan
    git -C $Dir fetch --depth 1 origin $Branch; if ($LASTEXITCODE) { throw 'git fetch failed' }
    git -C $Dir checkout -q -B $Branch FETCH_HEAD; if ($LASTEXITCODE) { throw 'git checkout failed' }
} else {
    Write-Host "`ncloning $Repo ($Branch) into $Dir..." -ForegroundColor Cyan
    git clone -c core.autocrlf=false --depth 1 -b $Branch $Repo $Dir; if ($LASTEXITCODE) { throw 'git clone failed' }
}
Write-Host "source at commit $(git -C $Dir log -1 --format='%h %s')"
$env:DXC = Find-Dxc
$env:RUSTFLAGS = '-C target-cpu=x86-64-v3'
$env:CARGO_ENCODED_RUSTFLAGS = ''
$env:CARGO_PROFILE_RELEASE_LTO = 'fat'
$env:CARGO_PROFILE_RELEASE_CODEGEN_UNITS = '1'
$env:VODKA_BUILD_ID = $BuildId
Push-Location $Dir
try {
    Write-Host "building vodka.exe (fat LTO, 1 codegen unit; this takes a while)..." -ForegroundColor Cyan
    cargo build --release --locked -p larp --target x86_64-pc-windows-msvc
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed (exit $LASTEXITCODE)" }
} finally { Pop-Location }
$exe = Join-Path $Dir 'target\x86_64-pc-windows-msvc\release\vodka.exe'
$hash = (Get-FileHash $exe -Algorithm SHA256).Hash
Write-Host "`nBuilt: $exe" -ForegroundColor Green
Write-Host "SHA-256: $hash"
Write-Host "Copy it to the gaming PC (keep the official vodka.exe as a backup)."
