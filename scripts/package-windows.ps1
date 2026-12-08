# Builds the Windows app and packs it for a release:
#
#   dist\Wren-X.Y.Z-windows-x64-setup.exe   the installer (Inno Setup)
#   dist\Wren-X.Y.Z-windows-x64.zip         the plain app folder
#
# Usage (PowerShell, from anywhere):
#   scripts\package-windows.ps1 -Version 1.2.3 [-BuildNumber 7] [-SkipBuild]
#
# Needs: Flutter, Rust (MSVC), Visual Studio Build Tools with C++, and
# Inno Setup 6 (free: https://jrsoftware.org/isinfo.php).
param(
  [Parameter(Mandatory = $true)][string]$Version,
  [int]$BuildNumber = 1,
  [switch]$SkipBuild
)
$ErrorActionPreference = 'Stop'

if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version must look like 1.2.3 (got '$Version')" }

$Root = Split-Path -Parent $PSScriptRoot
$AppDir = Join-Path $Root 'app'
$OutDir = Join-Path $Root 'dist'
$Release = Join-Path $AppDir 'build\windows\x64\runner\Release'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

if (-not $SkipBuild) {
  Write-Host "==> Building Wren $Version ($BuildNumber)"
  Push-Location $AppDir
  try {
    flutter build windows --release --build-name=$Version --build-number=$BuildNumber
    if ($LASTEXITCODE -ne 0) { throw 'flutter build windows failed' }
  } finally { Pop-Location }
}
if (-not (Test-Path (Join-Path $Release 'wren.exe'))) { throw "No app at $Release" }

# ---------------------------------------------------------------- installer
$iscc = (Get-Command iscc.exe -ErrorAction SilentlyContinue).Source
if (-not $iscc) {
  foreach ($dir in @("${env:ProgramFiles(x86)}\Inno Setup 6", "$env:ProgramFiles\Inno Setup 6", "$env:LOCALAPPDATA\Programs\Inno Setup 6")) {
    if (Test-Path "$dir\ISCC.exe") { $iscc = "$dir\ISCC.exe"; break }
  }
}
if (-not $iscc) { throw 'Inno Setup 6 (ISCC.exe) not found. Install it from https://jrsoftware.org/isinfo.php' }

Write-Host "==> Making the installer"
& $iscc /Q "/DAppVersion=$Version" "/DSourceDir=$Release" "/DOutputDir=$OutDir" (Join-Path $Root 'packaging\windows\wren.iss')
if ($LASTEXITCODE -ne 0) { throw 'Inno Setup failed' }

# ---------------------------------------------------------------- zip
Write-Host "==> Making the zip"
$name = "Wren-$Version-windows-x64"
$stage = Join-Path ([System.IO.Path]::GetTempPath()) ("wren-zip-" + [guid]::NewGuid())
$folder = Join-Path $stage $name
New-Item -ItemType Directory -Force -Path $folder | Out-Null
Copy-Item -Recurse -Path (Join-Path $Release '*') -Destination $folder
Copy-Item -Path (Join-Path $Root 'LICENSE') -Destination $folder
$zip = Join-Path $OutDir "$name.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path $folder -DestinationPath $zip -CompressionLevel Optimal
Remove-Item -Recurse -Force $stage

Write-Host "==> Done"
Get-ChildItem $OutDir -Filter "Wren-$Version-windows-*" | Format-Table Name, Length
