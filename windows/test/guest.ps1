# Build the production app and a separate test entry point with identical
# references, sources and assets. Use a fresh directory for each run.
param([Parameter(Mandatory = $true)][string]$Out)
$ErrorActionPreference = 'Stop'
if (Test-Path -LiteralPath $Out) { throw 'Choose a fresh test output directory' }
$win = Split-Path $PSScriptRoot
# Retain the build script's reference and resource lists for the test entry.
. (Join-Path $win 'build.ps1') -Out $Out | Out-Host
$guest = Join-Path (Get-Item -LiteralPath $Out).FullName 'GuestReconnect.exe'
Push-Location -LiteralPath $win
try {
  & "$fw\csc.exe" /nologo /codepage:65001 /optimize /target:exe /platform:x64 $refs $res '/main:GuestReconnect' "/out:$guest" 'sync\*.cs' '..\design\gen\windows\*.cs' '..\design\kit\windows\*.cs' 'test\GuestReconnect.cs' | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'compiling guest tests failed' }
  & $guest | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'guest tests failed' }
  $web = Join-Path (Split-Path $guest) 'WebConflict.exe'
  & "$fw\csc.exe" /nologo /codepage:65001 /optimize /target:exe /platform:x64 $refs $res '/main:WebConflict' "/out:$web" 'sync\*.cs' '..\design\gen\windows\*.cs' '..\design\kit\windows\*.cs' 'test\WebConflict.cs' | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'compiling web remote tests failed' }
  & $web normal | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'separate listener tests failed' }
  & $web | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'web conflict tests failed' }
  $audio = Join-Path (Split-Path $guest) 'InputGapTest.exe'
  & "$fw\csc.exe" /nologo /codepage:65001 /optimize /target:exe /platform:x64 $refs $res '/main:InputGapTest' "/out:$audio" 'sync\*.cs' '..\design\gen\windows\*.cs' '..\design\kit\windows\*.cs' 'test\NetworkBufferTest.cs' 'test\InputGapTest.cs' | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'compiling input tests failed' }
  & $audio | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'network input tests failed' }
} finally { Pop-Location }
$exe
