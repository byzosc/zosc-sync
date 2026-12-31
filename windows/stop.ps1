# Shared by install.ps1 and uninstall.ps1: where things are, admin rights, and how to stop what is running.

# Program Files: only admins can write there, and nobody else can have prepared the folder. Up to December 2026 it was ProgramData
$dir = Join-Path $(if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }) 'OscSync'
$oldDir = Join-Path $env:ProgramData 'OscSync'
$exe = Join-Path $dir 'OscSync.exe'
$entry = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OscSync' # the list of installed apps in Settings

function Test-Admin { (New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }

# Run the script again in a window with admin rights, and wait for it
function Start-Elevated([string]$file, [string]$more) {
  if ($Elevated) { throw 'this PC does not ask for admin rights (UAC is off). Sign in as an administrator and run this again' }
  $at = Split-Path $file
  if ($at -like '\\*' -or $at -match '[\[\]]' -or (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($at))).DriveType -eq 'Network') { throw "run $([IO.Path]::GetFileNameWithoutExtension($file)).cmd instead, from this folder an admin window can not start it" }
  Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$file`" -Elevated $more"
}

# Keep the window open long enough to read it: one that was opened for this closes by itself at the end
function Wait-Reader { if ($Elevated -or $env:OSCSYNC_WAIT) { [void](Read-Host 'Press Enter to close') } }

function Stop-OscSync {
  # ask it to stop playing first, so that the default speaker is put back
  try {
    $c = New-Object Net.Sockets.TcpClient('127.0.0.1', 8791); $s = $c.GetStream(); $s.ReadTimeout = 3000
    $b = [Text.Encoding]::ASCII.GetBytes("OSCSYNC 2 0 installer-000000 installer`n") + [byte[]](2, 3, 0, 0, 0) + [Text.Encoding]::ASCII.GetBytes('off')
    $s.Write($b, 0, $b.Length); Start-Sleep -Milliseconds 1500; $c.Close()
  } catch { }
  foreach ($t in 'OscSyncApp', 'OscSyncMedia') { Stop-ScheduledTask $t -ErrorAction SilentlyContinue }
  $ours = @(Get-Process OscSync, PcMedia -ErrorAction SilentlyContinue | Where-Object { $_.Path -and (Split-Path $_.Path) -in $dir, $oldDir })
  $ours | Stop-Process -Force -ErrorAction SilentlyContinue
  $ours | Wait-Process -Timeout 10 -ErrorAction SilentlyContinue # its file stays locked until it is really gone
}

# up to December 2026 volume and media keys were two more programs, one of them a service
function Remove-OldParts {
  if (Get-Service 'OscSyncVolume' -ErrorAction SilentlyContinue) { Stop-Service 'OscSyncVolume' -Force -ErrorAction SilentlyContinue; & (Join-Path $env:SystemRoot 'System32\sc.exe') delete 'OscSyncVolume' | Out-Null; Start-Sleep -Milliseconds 500 }
  Unregister-ScheduledTask 'OscSyncMedia' -Confirm:$false -ErrorAction SilentlyContinue
  try { Remove-NetFirewallRule -Name 'OscSyncVolume' -ErrorAction SilentlyContinue } catch { }
  # anybody may create folders in ProgramData. Only touch it if an admin made it and it is a real folder, or the delete could be led somewhere else
  $o = Get-Item -LiteralPath $oldDir -Force -ErrorAction SilentlyContinue
  if (-not $o -or ($o.Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Get-OwnerOf $oldDir) -notin 'S-1-5-32-544', 'S-1-5-18') { return }
  foreach ($f in 'OscSync.exe', 'OscSync.new.exe', 'PcVolume.exe', 'PcMedia.exe') { Remove-Item -LiteralPath (Join-Path $oldDir $f) -Force -ErrorAction SilentlyContinue }
  # only when nothing else is in it
  if (-not (Get-ChildItem -LiteralPath $oldDir -Force)) { Remove-Item -LiteralPath $oldDir -Force -ErrorAction SilentlyContinue }
}
function Get-OwnerOf([string]$path) { try { (Get-Acl -LiteralPath $path).GetOwner([Security.Principal.SecurityIdentifier]).Value } catch { '' } }
