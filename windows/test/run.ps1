# The whole test suite on Windows, with the compiler that comes with it. Needs Python. Builds in a temporary folder, installs nothing, makes no sound.
# Pure ASCII on purpose. powershell -ExecutionPolicy Bypass -File run.ps1
$ErrorActionPreference = 'Stop'; $env:PYTHONUTF8 = '1'
$win = Split-Path $PSScriptRoot; $out = Join-Path ([IO.Path]::GetTempPath()) ('OscSync test ' + [Guid]::NewGuid().ToString('N')); $code = 1
try {
  $exe = & (Join-Path $PSScriptRoot 'guest.ps1') -Out $out | Select-Object -Last 1
  # the same program with pretend sound devices, see fakes.cs
  $fakes = Join-Path $out 'fakes.exe'; Set-Location -LiteralPath $win; $res = @('/resource:sync\remote.html,remote.html')
  foreach ($f in 'gen\web\osc-tokens.css', 'gen\web\osc-font.css', 'gen\web\osc-tokens.js', 'gen\web\osc-icons.js', 'gen\web\osc-name.js', 'gen\web\icon-180.png', 'gen\web\icon-512.png', 'kit\web\osc-kit.css', 'kit\web\sync-disc.js', 'kit\web\osc-kit.js') { $res += "/resource:..\design\$f,$(Split-Path $f -Leaf)" }
  $src = @('Clock', 'Ring', 'NetworkBuffer', 'MainMix', 'Receivers', 'ExtraPods', 'TimedSpeaker', 'Store', 'Sync', 'Box', 'Gate', 'Hub', 'Web', 'Words', 'Face' | ForEach-Object { "sync\$_.cs" }) + '..\design\gen\windows\OscTokens.cs' + '..\design\kit\windows\SyncDisc.cs'
  & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /codepage:65001 /platform:x64 $res "/out:$fakes" 'test\fakes.cs' 'test\NetworkBufferTest.cs' 'test\ReceiverQueueTest.cs' 'test\SourceStopTest.cs' 'test\SourceRoom.cs' /main:World $src | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'compiling fakes failed' }
  $env:OSCSYNC_FAKES = $fakes
  & $fakes buffer | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'network buffer tests failed' }
  & $fakes queue | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'receiver queue tests failed' }
  & $fakes source-stop | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'source stop tests failed' }
  & $exe selftest outputs | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'receiver-only engine test failed' }
  & $exe selftest | Out-Host; $self = $LASTEXITCODE
  & $exe hands | Out-Host; $hands = $LASTEXITCODE
  & $exe paint (Join-Path $out 'portraits') | Out-Host; $hands += $LASTEXITCODE # every screen in both languages: does all the text fit?
  & python (Join-Path $PSScriptRoot 'all.py') $exe | Out-Host; $code = if ($LASTEXITCODE -or $hands -or $self) { 1 } else { 0 }
} finally {
  Get-Process OscSync, fakes -ErrorAction SilentlyContinue | Where-Object { $_.Path -and (Split-Path $_.Path) -eq $out } | Stop-Process -Force
  Start-Sleep 1; Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue
}
exit $code
