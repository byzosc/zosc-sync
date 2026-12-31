# Remove everything install.ps1 created. Settings and the list of allowed devices stay in %APPDATA%\OscSync.
# Run uninstall.cmd, or remove ZoscSync under Settings, Apps
param([switch]$Elevated) # set by itself
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'stop.ps1')
trap { Write-Host "ZoscSync was not removed completely: $_" -ForegroundColor Red; Wait-Reader; exit 2 }
if (-not (Test-Admin)) { Start-Elevated $PSCommandPath ''; return }
Stop-OscSync
Unregister-ScheduledTask 'OscSyncApp' -Confirm:$false -ErrorAction SilentlyContinue
foreach ($r in 'OscSyncApp', 'OscSyncHub', 'OscSyncWeb') { try { Remove-NetFirewallRule -Name $r -ErrorAction SilentlyContinue } catch { } }
foreach ($f in 'OscSync.exe', 'OscSync.exe.old', 'uninstall.ps1', 'stop.ps1') { Remove-Item -LiteralPath (Join-Path $dir $f) -Force -ErrorAction SilentlyContinue }
$fresh = Join-Path $dir 'new'
if (Test-Path -LiteralPath $fresh) { Remove-Item -LiteralPath $fresh -Recurse -Force }
if ((Test-Path -LiteralPath $dir) -and -not (Get-ChildItem -LiteralPath $dir -Force)) { Remove-Item -LiteralPath $dir -Force }
Remove-OldParts
Remove-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'ZoscSync.lnk') -Force -ErrorAction SilentlyContinue
Remove-Item -Path $entry -Recurse -Force -ErrorAction SilentlyContinue
if (Test-Path -LiteralPath $exe) { throw "$exe is still in use. Restart the PC and run this again" }
'ZoscSync is removed.'
Wait-Reader
