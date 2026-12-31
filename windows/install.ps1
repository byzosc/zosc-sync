# Install or update ZoscSync on this PC: compiles it, starts it at sign-in, opens the firewall for the home network.
# Pure ASCII on purpose: Windows PowerShell reads files without a BOM in the local code page.
# Run install.cmd, or as administrator: powershell -ExecutionPolicy Bypass -File install.ps1 [-User NAME]
param([string]$User, # whose sign-in starts it. Only needed when several people are signed in
  [switch]$Elevated) # set by itself
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'stop.ps1')
trap { Write-Host "ZoscSync was not installed: $_" -ForegroundColor Red; Wait-Reader; exit 2 }
# A managed speaker host must be kept in step with the desktop program.
# Never replace just its client or migrate its startup path under it.
foreach ($location in $dir, $oldDir) {
  if (Test-Path -LiteralPath (Join-Path $location 'OscSyncSpeaker.exe')) {
    throw 'This PC uses the managed speaker host. Use windows\update.ps1 in the speaker management session to update both programs.'
  }
}
if (-not (Test-Admin)) { Start-Elevated $PSCommandPath $(if ($User) { "-User `"$User`"" }); return }

# Whoever is at the desktop, not whoever typed the admin password: on a standard account those are two people
$me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
function Get-OwnerSid {
  if ($User) { return (New-Object Security.Principal.NTAccount $User).Translate([Security.Principal.SecurityIdentifier]).Value }
  # this desktop first: an admin may be signed in as well, on another one
  $all = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'"); $mine = @($all | Where-Object { $_.SessionId -eq (Get-Process -Id $PID).SessionId }); if ($mine.Count) { $all = $mine }
  $here = @($all | ForEach-Object { (Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid).Sid } | Where-Object { $_ } | Sort-Object -Unique)
  if ($here.Count -eq 0 -or $here -contains $me) { return $me }
  if ($here.Count -eq 1) { return $here[0] }
  throw 'several people are signed in, say who will use ZoscSync: install.cmd -User NAME'
}
$sid = Get-OwnerSid
$who = try { (New-Object Security.Principal.SecurityIdentifier $sid).Translate([Security.Principal.NTAccount]).Value } catch { $sid }

# Compile next to the old one and see that this PC runs it. If not (some block programs nobody knows), what is installed keeps running
$fresh = Join-Path $dir 'new'
$new = & (Join-Path $PSScriptRoot 'build.ps1') -Out $fresh | Select-Object -Last 1
try { & $new selftest | Out-Null; $ok = $LASTEXITCODE -eq 0 } catch { $ok = $false; Write-Warning "$_" }
if (-not $ok) { Remove-Item -LiteralPath $fresh -Recurse -Force -ErrorAction SilentlyContinue; throw 'this PC does not run the new OscSync.exe, nothing was changed. Smart App Control, antivirus or a company policy may have blocked it' }

# From here on: all of it, or back to how it was
$old = "$exe.old"; $kept = $false
Stop-OscSync
try {
  Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue
  if (Test-Path -LiteralPath $exe) { Move-Item -LiteralPath $exe -Destination $old -Force; $kept = $true } # Move-Item onto a file deletes it first, and then may fail
  Move-Item -LiteralPath $new -Destination $exe

  $set = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 4
  # a SID survives renamed accounts, Microsoft accounts and names in any script; the name is the fallback
  $done = $false
  foreach ($u in $sid, $who) {
    try {
      Register-ScheduledTask 'OscSyncApp' -Force -Action (New-ScheduledTaskAction -Execute "`"$exe`"") -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $u) -Principal (New-ScheduledTaskPrincipal -UserId $u -LogonType Interactive) -Settings $set -ErrorAction Stop | Out-Null
      $done = $true; break
    } catch { $why = $_ }
  }
  if (-not $done) { throw "could not register the sign-in task for ${who}: $why" }
} catch {
  if ($kept) { Remove-Item -LiteralPath $exe -Force -ErrorAction SilentlyContinue; Move-Item -LiteralPath $old -Destination $exe -ErrorAction SilentlyContinue }
  foreach ($t in 'OscSyncApp', 'OscSyncMedia') { Start-ScheduledTask $t -ErrorAction SilentlyContinue } # whatever was there runs again
  throw
}
Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $fresh -Recurse -Force -ErrorAction SilentlyContinue

# Installed. What follows is worth a warning, not worth going back.
# Home network and Tailscale only. With the firewall service off this fails, and nothing is blocked either
$near = 'LocalSubnet', '100.64.0.0/10'
$rules = @(
  @{ Name = 'OscSyncApp'; DisplayName = 'ZoscSync (HomePod clock)'; Protocol = 'UDP'; RemoteAddress = 'LocalSubnet' },
  @{ Name = 'OscSyncHub'; DisplayName = 'ZoscSync (phones and Macs)'; Protocol = 'TCP'; LocalPort = 8791; RemoteAddress = $near },
  @{ Name = 'OscSyncWeb'; DisplayName = 'ZoscSync (web remote)'; Protocol = 'TCP'; LocalPort = 8788; RemoteAddress = $near })
foreach ($r in $rules) {
  try { Remove-NetFirewallRule -Name $r.Name -ErrorAction SilentlyContinue; New-NetFirewallRule @r -Direction Inbound -Action Allow -Program $exe -ErrorAction Stop | Out-Null } catch { Write-Warning "firewall rule $($r.Name), phones may not get through: $_" }
}
try {
  $menu = [Environment]::GetFolderPath('CommonPrograms')
  $shell = New-Object -ComObject WScript.Shell
  $linkPath = Join-Path $menu 'ZoscSync.lnk'
  $legacyLink = Join-Path $menu 'OscSync.lnk'
  if ((Test-Path -LiteralPath $legacyLink) -and !(Test-Path -LiteralPath $linkPath) -and
      $shell.CreateShortcut($legacyLink).TargetPath -eq $exe) {
    Move-Item -LiteralPath $legacyLink -Destination $linkPath -ErrorAction Stop
  }
  $lnk = $shell.CreateShortcut($linkPath)
  $lnk.TargetPath = $exe; $lnk.Arguments = 'show'; $lnk.Description = 'ZoscSync'; $lnk.Save()
} catch { Write-Warning "start menu: $_" }
# so that it can be removed from Settings, also when this folder is long gone
try {
  foreach ($f in 'uninstall.ps1', 'stop.ps1') { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $f) -Destination $dir -Force }
  New-Item -Path $entry -Force | Out-Null
  $about = @{ DisplayName = 'ZoscSync'; DisplayIcon = $exe; InstallLocation = $dir; UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $dir 'uninstall.ps1')`""; NoModify = 1; NoRepair = 1 }
  foreach ($k in $about.Keys) { Set-ItemProperty -Path $entry -Name $k -Value $about[$k] }
} catch { Write-Warning "list of installed apps: $_" }
try { Remove-OldParts } catch { Write-Warning "parts of an older version are left: $_" }

Start-ScheduledTask 'OscSyncApp' -ErrorAction SilentlyContinue
Start-Sleep 2
$run = @(Get-Process OscSync -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe })
if ($run.Count) { "ZoscSync is running for $who (pid $($run[0].Id), session $($run[0].SessionId))." }
else {
  $last = try { (Get-ScheduledTaskInfo 'OscSyncApp').LastTaskResult } catch { '?' }
  "ZoscSync is installed. It is not running yet (task result $last) and starts the next time $who signs in."
}
if (-not (Get-CimInstance Win32_SoundDevice -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'Steam Streaming Speakers*' })) {
  'Phones and Macs can play through this PC right away. To send this PC''s own sound to the HomePod as well, install Steam and its streaming speakers.'
}
Wait-Reader
