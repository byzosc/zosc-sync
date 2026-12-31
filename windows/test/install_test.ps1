# Runs install.ps1 and uninstall.ps1 against pretend commands: no real task, service, firewall rule or registry entry is touched, folders are temporary.
# pwsh -File install_test.ps1 -Case NAME. test_install.py runs all cases and looks at what they print. Never without the stand-ins below.
param([string]$Case, [string]$Work)
$ErrorActionPreference = 'Stop'
$env:ProgramW6432 = Join-Path $Work 'Program Files'; $env:ProgramData = Join-Path $Work 'ProgramData'; $env:SystemRoot = Join-Path $Work 'Windows'; $env:OSCSYNC_WAIT = ''
$src = Join-Path $Work 'src (a, b)'; New-Item -ItemType Directory -Force $src, $env:ProgramW6432, $env:ProgramData, (Join-Path $env:SystemRoot 'System32') | Out-Null
$sc = Join-Path $env:SystemRoot 'System32/sc.exe'; Set-Content $sc ('#!/bin/sh', 'echo "@ sc $*" >&2'); if ($IsLinux) { chmod +x $sc }
foreach ($f in 'install.ps1', 'uninstall.ps1', 'stop.ps1') { Copy-Item (Join-Path (Split-Path $PSScriptRoot) $f) $src }
# stands in for the compiler: the "program" is a script that says how its self-test went
@'
param([string]$Out)
if ($env:T_CASE -eq 'nocompile') { throw 'compiling failed (1)' }
New-Item -ItemType Directory -Force $Out | Out-Null; $e = Join-Path $Out 'OscSync.exe'
Set-Content $e "#!/bin/sh`necho new`nexit $(if ($env:T_CASE -eq 'blocked') { 1 } else { 0 })"; if ($IsLinux) { chmod +x $e }; 'chatter of the compiler'; $e
'@ | Set-Content (Join-Path $src 'build.ps1')
$env:T_CASE = $Case
function global:Say([string]$s) { Write-Host "@ $s" }

# ---- the stand-ins. Functions win over the real commands
function global:Get-CimInstance { param($ClassName, $Filter, $ErrorAction) if ($ClassName -eq 'Win32_Process') { [pscustomobject]@{ SessionId = (Get-Process -Id $PID).SessionId; Sid = 'S-1-5-21-1-2-3-1001' }; if ($env:T_CASE -eq 'two') { [pscustomobject]@{ SessionId = (Get-Process -Id $PID).SessionId; Sid = 'S-1-5-21-1-2-3-1002' } } } }
function global:Invoke-CimMethod { param($InputObject, $MethodName) [pscustomobject]@{ Sid = $InputObject.Sid } }
function global:Stop-ScheduledTask { param($TaskName, $ErrorAction) Say "stop task $TaskName" }
function global:Start-ScheduledTask { param($TaskName, $ErrorAction) Say "start task $TaskName with $(if (Test-Path $exe) { (Get-Content $exe)[1] } else { 'nothing' })" }
function global:Unregister-ScheduledTask { param($TaskName, $Confirm, $ErrorAction) Say "remove task $TaskName" }
function global:Register-ScheduledTask { param($TaskName, [switch]$Force, $Action, $Trigger, $Principal, $Settings, $ErrorAction) if ($env:T_CASE -eq 'notask' -or ($env:T_CASE -eq 'nosid' -and $Principal -like 'S-1*')) { if ($ErrorAction -eq 'Stop') { throw 'no mapping' } else { Write-Error 'no mapping' -ErrorAction Continue; return } }; Say "task $TaskName for $Principal runs $Action" }
function global:New-ScheduledTaskAction { param($Execute) $Execute }
function global:New-ScheduledTaskTrigger { param([switch]$AtLogOn, $User) $User }
function global:New-ScheduledTaskPrincipal { param($UserId, $LogonType) $UserId }
function global:New-ScheduledTaskSettingsSet { param($ExecutionTimeLimit, $RestartCount, $RestartInterval, [switch]$AllowStartIfOnBatteries, [switch]$DontStopIfGoingOnBatteries, $Priority) 'set' }
function global:Get-ScheduledTaskInfo { param($TaskName) [pscustomobject]@{ LastTaskResult = 267009 } }
function global:Remove-NetFirewallRule { param($Name, $ErrorAction) Say "rule off $Name" }
function global:New-NetFirewallRule { param($Name, $DisplayName, $Protocol, $LocalPort, $RemoteAddress, $Direction, $Action, $Program, $ErrorAction) if ($env:T_CASE -eq 'nofirewall') { throw 'the service is off' }; Say "rule on $Name $Protocol $LocalPort from $RemoteAddress" }
function global:Get-Service { param($Name, $ErrorAction) if ($env:T_CASE -eq 'upgrade') { 'there' } }
function global:Stop-Service { param($Name, [switch]$Force, $ErrorAction) Say "stop service $Name" }
function global:Set-ItemProperty { param($Path, $Name, $Value) if ($env:T_CASE -eq 'nolist') { throw 'access denied' }; Say "listed $Name=$Value" }
function global:Start-Sleep { param($Seconds, $Milliseconds) }
function global:Read-Host { param($Prompt) Say 'waits for Enter' }
function global:New-Object { param([Parameter(Position = 0)]$TypeName, [Parameter(Position = 1)]$ArgumentList, $ComObject)
  if ($ComObject) { if ($env:T_CASE -eq 'nolink') { throw 'no shell' }; $l = [pscustomobject]@{ TargetPath = ''; Arguments = ''; Description = '' }; $l | Add-Member ScriptMethod Save { Say "shortcut to $($this.TargetPath) $($this.Arguments)" }; $w = [pscustomobject]@{ L = $l }; $w | Add-Member ScriptMethod CreateShortcut { param($p) $this.L }; return $w }
  if ($TypeName -like 'Net.Sockets*') { throw 'nobody there' }
  if ($TypeName -like '*SecurityIdentifier') { $o = [pscustomobject]@{}; $o | Add-Member ScriptMethod Translate { [pscustomobject]@{ Value = 'PC\Somebody' } }; return $o }
  Microsoft.PowerShell.Utility\New-Object -TypeName $TypeName -ArgumentList $ArgumentList }
# the parts of stop.ps1 that ask Windows itself
$s = Join-Path $src 'stop.ps1'; $t = Get-Content -Raw $s
$t = $t -replace '(?m)^function Test-Admin .*$', 'function Test-Admin { $env:T_CASE -ne "plain" -and $env:T_CASE -ne "nouac" }' -replace "'HKLM:[^']*'", "(Join-Path `$env:ProgramData 'registry')" -replace '(?m)^function Get-OwnerOf.*$', 'function Get-OwnerOf($p) { if ($env:T_CASE -eq "stranger") { "S-1-5-21-9" } else { "S-1-5-32-544" } }'
$t += "`nfunction Start-Process { param([Parameter(Position = 0)]`$FilePath, `$Verb, [switch]`$Wait, `$ArgumentList) Say `"elevate: `$FilePath `$ArgumentList`" }`n"
Set-Content $s $t
$i = Join-Path $src 'install.ps1'; (Get-Content -Raw $i) -replace '\[Security\.Principal\.WindowsIdentity\]::GetCurrent\(\)\.User\.Value', "'S-1-5-21-1-2-3-500'" | Set-Content $i
foreach ($f in $i, (Join-Path $src 'uninstall.ps1')) { (Get-Content -Raw $f) -replace "\[Environment\]::GetFolderPath\('CommonPrograms'\)", '$env:ProgramData' | Set-Content $f }

# ---- the cases
$dir = Join-Path $env:ProgramW6432 'OscSync'; $global:exe = Join-Path $dir 'OscSync.exe'; $oldDir = Join-Path $env:ProgramData 'OscSync'
function Old-One { New-Item -ItemType Directory -Force $dir | Out-Null; Set-Content $exe "#!/bin/sh`necho old`nexit 0" }
if ($Case -notin 'fresh', 'plain', 'nouac') { Old-One }
if ($Case -in 'upgrade', 'stranger') { New-Item -ItemType Directory -Force $oldDir | Out-Null; foreach ($f in 'OscSync.exe', 'PcVolume.exe') { Set-Content (Join-Path $oldDir $f) 'x' } }
if ($Case -eq 'junction') { $keep = Join-Path $Work 'elsewhere'; New-Item -ItemType Directory -Force $keep | Out-Null; Set-Content (Join-Path $keep 'OscSync.exe') 'precious'; New-Item -ItemType SymbolicLink -Path $oldDir -Target $keep | Out-Null }
$more = @{}; if ($Case -eq 'nouac') { $more.Elevated = $true }; if ($Case -eq 'plain') { $more.User = 'Zhang San' }
if ($Case -eq 'remove') { New-Item -ItemType Directory -Force (Join-Path $env:ProgramData 'registry') | Out-Null; & (Join-Path $src 'uninstall.ps1') } else { & $i @more }
Say "exit $LASTEXITCODE"
$left = @(Get-ChildItem -Recurse -File $env:ProgramW6432, $env:ProgramData -ErrorAction SilentlyContinue | ForEach-Object Name | Sort-Object); Say "left: $($left -join ' ')"; if (Test-Path $exe) { Say "exe: $((Get-Content $exe)[1])" }; if ($Case -eq 'junction') { Say "elsewhere: $(Get-Content (Join-Path $keep 'OscSync.exe'))" }
