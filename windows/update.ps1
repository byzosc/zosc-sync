# In-place update for an existing desktop app plus its same-user, session-zero
# speaker host. Run from that user's local management session with the two
# packaged binaries next to windows/. No task registration or system changes.
[CmdletBinding()]
param([switch]$CheckOnly)

function Get-OscHash([string]$File) {
    $item = Get-Item -LiteralPath $File -Force -ErrorAction Stop
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected binary path' }
    (Get-FileHash -LiteralPath $File -Algorithm SHA256 -ErrorAction Stop).Hash
}

# Stage both files before pausing anything. Each replace creates its own exact
# backup, including when the two installed binaries were different versions.
function Update-OscFiles([string]$Current, [string]$Source, [scriptblock]$Pause, [scriptblock]$Resume,
                         [scriptblock]$Verify, [switch]$Preview) {
    $ErrorActionPreference = 'Stop'
    $names = 'OscSync.exe', 'OscSyncSpeaker.exe'
    $prior = @{}
    $digest = Get-OscHash (Join-Path $Source $names[0])
    foreach ($n in $names) {
        if ((Get-OscHash (Join-Path $Source $n)) -ne $digest) { throw 'The package contains different builds' }
        $prior[$n] = Get-OscHash (Join-Path $Current $n)
    }
    if ($Preview) { return 'Preflight passed' }
    if (@($prior.Values | Where-Object { $_ -ne $digest }).Count) {
        $backup = Join-Path $Current ('before-' + [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $backup -ErrorAction Stop
        foreach ($n in $names) {
            $staged = Join-Path $backup "$n.next"
            [IO.File]::Copy((Join-Path $Source $n), $staged)
            if ((Get-OscHash $staged) -ne $digest) { throw 'Staged binary differs from package' }
        }
        $applied = @()
        $starting = $false
        try {
            & $Pause $false
            foreach ($n in $names) {
                $dest = Join-Path $Current $n
                if ((Get-OscHash $dest) -ne $prior[$n]) { throw 'Concurrent update detected' }
                [IO.File]::Replace((Join-Path $backup "$n.next"), $dest, (Join-Path $backup $n))
                $applied += $n
                if ((Get-OscHash $dest) -ne $digest) { throw 'Installed binary differs from package' }
            }
            $starting = $true
            & $Resume
            & $Verify $true
            return ('Updated both programs. Backup: ' + (Split-Path -Leaf $backup))
        } catch {
            $cause = $_
            try {
                if ($starting) { & $Pause $true }
                foreach ($n in $applied) {
                    $path = Join-Path $Current $n
                    $saved = Join-Path $backup $n
                    if ((Get-OscHash $saved) -ne $prior[$n] -or (Get-OscHash $path) -ne $digest) { throw 'Rollback conflict' }
                    [IO.File]::Replace($saved, $path, (Join-Path $backup "$n.failed"))
                }
                foreach ($n in $names) {
                    if ((Get-OscHash (Join-Path $Current $n)) -ne $prior[$n]) { throw 'Rollback verification failed' }
                }
                & $Resume
                & $Verify $false
            } catch { throw ('Check the installation. Recovery directory: ' + (Split-Path -Leaf $backup)) }
            throw ('Previous pair restored after update failure at line ' + $cause.InvocationInfo.ScriptLineNumber)
        }
    } else {
        & $Verify $true
        return 'Both programs are already current'
    }
}

function Assert-OscPath([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked installation path' }
    $acl = Get-Acl -LiteralPath $Path
    $allowed = $owner.Value, 'S-1-5-18', 'S-1-5-32-544'
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $allowed) { throw 'Unexpected installation owner' }
    $writes = [Security.AccessControl.FileSystemRights]'Write, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
    foreach ($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($rule.IdentityReference.Value -notin $allowed -and $rule.AccessControlType -eq 'Allow' -and
            !($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and
            ($rule.FileSystemRights -band $writes)) { throw 'Installation writable by another user' }
    }
}

function Get-OscRunning([string]$Name) {
    $rows = @(Get-CimInstance Win32_Process -Filter "Name='$Name.exe'")
    if ($rows.Count -eq 0) { return }
    $row = $rows[0]
    $path = Join-Path $folder "$Name.exe"
    $speaker = $Name -eq 'OscSyncSpeaker'
    if ($rows.Count -ne 1 -or $row.ExecutablePath -ne $path -or
        ($row.SessionId -eq 0) -ne $speaker -or
        (Invoke-CimMethod -InputObject $row -MethodName GetOwnerSid).Sid -ne $owner.Value) { throw 'Unexpected process or owner' }
    if ($speaker -and $row.CommandLine -notmatch ('^"?' + [regex]::Escape($path) + '"?\s+speaker-host\s*$')) { throw 'Unexpected speaker process' }
    $process = Get-Process -Id $row.ProcessId -ErrorAction Stop
    if ($process.Path -ne $path) { throw 'Process changed' }
    return $process
}

function Get-OscStartup {
    $task = Get-ScheduledTask -TaskName OscSyncApp -TaskPath '\' -ErrorAction Stop
    $account = $task.Principal.UserId
    if ($account -ne $owner.Value) { $account = [Security.Principal.NTAccount]::new($account).Translate([Security.Principal.SecurityIdentifier]).Value }
    if ($account -ne $owner.Value -or $task.Principal.LogonType -ne 'Interactive' -or
        !$task.Settings.Enabled -or @($task.Actions).Count -ne 1 -or $task.Actions[0].Execute.Trim('"') -ne $program -or
        ![string]::IsNullOrWhiteSpace($task.Actions[0].Arguments)) { throw 'Different app startup entry' }
    return $task
}

# An idle app can still list connected listeners and remembered AirPlay rows.
# Require an explicit stopped state and reject any active source or receiver.
function Test-OscIdle($Status) {
    return ($Status.phase -eq 'off' -and $Status.calibration -ne 'running' -and
        $Status.source -eq '' -and $null -ne $Status.targets -and
        $null -ne $Status.receivers -and !@($Status.receivers | Where-Object { $_.on -ne $false }).Count)
}

# Verify TCP ownership first. No remote commands, audio output or microphone.
function Test-OscListener($App, [switch]$RequireIdle) {
    $ports = @(Get-NetTCPConnection -LocalPort 8791 -State Listen -ErrorAction SilentlyContinue)
    if ($ports.Count -ne 1 -or $ports[0].OwningProcess -ne $App.Id -or $App.HasExited) { return $false }
    $client = [Net.Sockets.TcpClient]::new()
    try {
        $client.ReceiveTimeout = 2500
        $client.Connect([Net.IPAddress]::Loopback,8791)
        $stream = $client.GetStream()
        $greeting = [Text.Encoding]::ASCII.GetBytes("OSCSYNC 2 0 " + [guid]::NewGuid().ToString('N') + " Update" + [char]10)
        $stream.Write($greeting,0,$greeting.Length)
        $reader = [IO.StreamReader]::new($stream)
        $status = $reader.ReadLine() | ConvertFrom-Json
        if (!$RequireIdle) { return ($null -ne $status.phase -and $null -ne $status.targets) }
        return (Test-OscIdle $status)
    } catch { return $false } finally { $client.Close() }
}

function Stop-OscPair {
    $main = Get-OscRunning OscSync
    $helper = Get-OscRunning OscSyncSpeaker
    if ($main) {
        $task = Get-OscStartup
        if ($task.State -ne 'Running') { throw 'App is not managed by its startup entry' }
        Stop-ScheduledTask -InputObject $task -ErrorAction Stop
        if (!$main.WaitForExit(10000)) { throw 'Desktop app still running' }
    }
    if ($helper -and !$helper.HasExited) {
        $helper.Kill()
        if (!$helper.WaitForExit(10000)) { throw 'Speaker process still running' }
    }
}

function Start-OscPair {
    if (!(Get-OscRunning OscSyncSpeaker)) {
        $result = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
            CommandLine = ('"' + $speakerPath + '" speaker-host')
            CurrentDirectory = $folder
        }
        if ($result.ReturnValue -ne 0) { throw 'Speaker startup failed' }
    }
    if (!(Get-OscRunning OscSync)) { Start-ScheduledTask -InputObject (Get-OscStartup) -ErrorAction Stop }
}

# Windows PowerShell may return before a GUI executable finishes. Read its
# exit code and captured output from that exact child, without a console.
function Invoke-OscProgram([string]$File,[string]$Action) {
    $info = [Diagnostics.ProcessStartInfo]::new($File,$Action)
    $info.WorkingDirectory = Split-Path -LiteralPath $File
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $child = [Diagnostics.Process]::Start($info)
    try {
        $out = $child.StandardOutput.ReadToEndAsync()
        $err = $child.StandardError.ReadToEndAsync()
        if (!$child.WaitForExit(10000)) {
            $child.Kill()
            throw 'Timed out checking app'
        }
        [pscustomobject]@{ Code = $child.ExitCode; Text = $out.Result.Trim() }
    } finally { $child.Dispose() }
}

function Test-OscPair([bool]$NewBuild) {
    $until = [DateTime]::UtcNow.AddSeconds(18)
    do {
        Start-Sleep -Milliseconds 400
        $main = Get-OscRunning OscSync
        $helper = Get-OscRunning OscSyncSpeaker
        if ($main -and $helper -and (Test-OscListener $main)) {
            if (!$NewBuild) { return }
            $read = Invoke-OscProgram $program speaker-info
            if ($read.Code -eq 0 -and $read.Text -match '^Speaker helper ready, outputs \d+, saved output (True|False)$') {
                Write-Host $read.Text
                return
            }
        }
    } while ([DateTime]::UtcNow -lt $until)
    throw 'App or speaker health check failed'
}

function Update-OscPair([switch]$Preview) {
    $ErrorActionPreference = 'Stop'
    if ((Get-Process -Id $PID).SessionId -ne 0) { throw 'Run in the existing speaker management session' }
    $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $apps = @(Get-Process -Name OscSync -ErrorAction Stop)
    if ($apps.Count -ne 1) { throw 'Expected a single running app' }
    $program = $apps[0].Path
    $folder = Split-Path -LiteralPath $program
    $speakerPath = Join-Path $folder 'OscSyncSpeaker.exe'
    $locations = @([Environment]::GetFolderPath('ProgramFiles'), [Environment]::GetFolderPath('CommonApplicationData')) |
        ForEach-Object { Join-Path $_ 'OscSync' }
    if ($folder -notin $locations) { throw 'Unknown installation directory' }
    foreach ($path in $folder,$program,$speakerPath) { Assert-OscPath $path }
    $main = Get-OscRunning OscSync
    if (!$main -or !(Get-OscRunning OscSyncSpeaker) -or (Get-OscStartup).State -ne 'Running') { throw 'App pair not running' }
    $config = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'OscSync\sync.ini'
    $prefs = Get-Content -LiteralPath $config -Encoding UTF8
    if (!($prefs -match '^seen=1$') -or ($prefs -match '^restore=.+')) { throw 'First run or audio recovery pending' }
    if (!(Test-OscListener $main -RequireIdle)) { throw 'Wait for the app to be idle' }
    $source = Split-Path -Parent $PSScriptRoot
    $next = Join-Path $source 'OscSync.exe'
    if ((Get-OscHash $next) -ne (Get-OscHash (Join-Path $source 'OscSyncSpeaker.exe'))) { throw 'Incomplete package' }
    if ((Invoke-OscProgram $next selftest).Code -ne 0) { throw 'New app failed selftest' }
    Update-OscFiles -Current $folder -Source $source -Pause {
        param($recovering)
        if (!$recovering -and !(Test-OscListener $main -RequireIdle)) { throw 'Playback resumed before update' }
        Stop-OscPair
    } -Resume { Start-OscPair } -Verify {
        param($updated)
        Test-OscPair $updated
    } -Preview:$Preview
}

if ($MyInvocation.InvocationName -ne '.') {
    $lock = [Threading.Mutex]::new($false,'OscSyncPairedUpdate')
    try {
        try { $held = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (!$held) { throw 'Another update is running' }
        Update-OscPair -Preview:$CheckOnly
    } finally {
        if ($held) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
}
