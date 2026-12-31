# Compile OscSync.exe with the compiler that comes with Windows. Installs nothing, changes nothing else. Pure ASCII on purpose.
# powershell -ExecutionPolicy Bypass -File build.ps1 -Out C:\some\folder
param([Parameter(Mandatory = $true)][string]$Out)
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitOperatingSystem) { throw 'ZoscSync needs 64-bit Windows' }
# older versions do not have the media controls API this is built on
if ([Environment]::OSVersion.Version.Build -lt 17763) { throw 'ZoscSync needs Windows 10 version 1809 or later' }
$fw = "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319"
# a 32-bit PowerShell sees SysWOW64 when it asks for System32
$md = if ([Environment]::Is64BitProcess) { "$env:SystemRoot\System32\WinMetadata" } else { "$env:SystemRoot\Sysnative\WinMetadata" }
foreach ($f in "$fw\csc.exe", "$md\Windows.Media.winmd") { if (-not (Test-Path -LiteralPath $f)) { throw "this Windows is missing $f" } }
if (-not (Test-Path -LiteralPath (Join-Path (Split-Path $PSScriptRoot) 'design'))) { throw 'the folder "design" is missing next to "windows". Unzip everything' }
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$exe = Join-Path (Get-Item -LiteralPath $Out).FullName 'OscSync.exe'
$refs = "$fw\System.dll", "$fw\System.Core.dll", "$fw\System.Numerics.dll", "$fw\System.Drawing.dll", "$fw\System.Windows.Forms.dll", "$fw\Accessibility.dll", "$fw\System.Runtime.dll", "$fw\System.Runtime.InteropServices.WindowsRuntime.dll", "$md\Windows.Media.winmd", "$md\Windows.Foundation.winmd", "$md\Windows.Storage.winmd" | ForEach-Object { "/r:$_" }
# From here on relative paths: the compiler splits /resource at commas, and folders are called "Acme, Inc" too.
# The web remote is put together from these when it is asked for
$res = @('/resource:sync\remote.html,remote.html')
foreach ($f in 'gen\web\osc-tokens.css', 'gen\web\osc-font.css', 'gen\web\osc-tokens.js', 'gen\web\osc-icons.js', 'gen\web\osc-name.js', 'gen\web\icon-180.png', 'gen\web\icon-512.png', 'kit\web\osc-kit.css', 'kit\web\sync-disc.js', 'kit\web\osc-kit.js') { $res += "/resource:..\design\$f,$(Split-Path $f -Leaf)" }
Push-Location -LiteralPath $PSScriptRoot
try {
  & "$fw\csc.exe" /nologo /codepage:65001 /optimize /target:winexe /platform:x64 $refs '/win32icon:..\design\gen\windows\app.ico' $res "/out:$exe" 'sync\*.cs' '..\design\gen\windows\*.cs' '..\design\kit\windows\*.cs' | Out-Host
} finally { Pop-Location }
if ($LASTEXITCODE -ne 0) { throw "compiling failed ($LASTEXITCODE)" }
$exe
