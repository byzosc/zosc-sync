# Standalone Windows file transaction tests. All files here are disposable
# fixtures. Process, network and task control callbacks are test doubles.
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'update.ps1')
$work = Join-Path $env:TEMP ('oscsync-pair-check-' + [guid]::NewGuid().ToString('N'))
$files = 'OscSync.exe','OscSyncSpeaker.exe'
function Assert-Result([bool]$OK, [string]$Label) { if (!$OK) { throw "FAIL $case $Label" } }
foreach ($case in 'empty','standby','playing','starting','calibrating','source','selected','incomplete') {
    $s = '{"phase":"off","source":"","targets":{},"receivers":[]}' | ConvertFrom-Json
    switch ($case) {
        'standby' { $s.receivers = @(@{ on = $false },@{ on = $false }) }
        'playing' { $s.phase = 'on' }
        'starting' { $s.phase = 'connecting' }
        'calibrating' { $s | Add-Member NoteProperty calibration 'running' }
        'source' { $s.source = 'active' }
        'selected' { $s.receivers = @(@{ on = $false },@{ on = $true }) }
        'incomplete' { $s.receivers = $null }
    }
    Assert-Result ((Test-OscIdle $s) -eq ($case -in 'empty','standby')) 'idle'
    Write-Output "PASS $case"
}
foreach ($case in 'upgrade','helper-only','repeat','preview','different','absent','busy','locked-helper','start-failed','health-failed','failed-recovery') {
    $here = Join-Path $work "$case\installed"
    $package = Join-Path $work "$case\package"
    $null = [IO.Directory]::CreateDirectory($here)
    $null = [IO.Directory]::CreateDirectory($package)
    $old = @('old app','old helper')
    if ($case -eq 'helper-only') { $old[0] = 'new' }
    if ($case -eq 'repeat') { $old = @('new','new') }
    for ($i=0; $i -lt 2; $i++) {
        [IO.File]::WriteAllText((Join-Path $here $files[$i]),$old[$i])
        if ($case -eq 'absent' -and $i -eq 1) { continue }
        $data = if ($case -eq 'different' -and $i -eq 1) { 'different' } else { 'new' }
        [IO.File]::WriteAllText((Join-Path $package $files[$i]),$data)
    }
    $sentinel = Join-Path $here 'settings.ini'
    [IO.File]::WriteAllText($sentinel,'unchanged')
    $calls = [Collections.Generic.List[string]]::new()
    $second = Join-Path $here $files[1]
    $handle = $null
    if ($case -eq 'locked-helper') { $handle = [IO.File]::Open($second,'Open','Read','Read') }
    $failure = ''
    try {
        $msg = Update-OscFiles $here $package {
            param($recovering)
            if ($recovering -ne ($calls.Count -gt 0)) { throw 'unexpected recovery mode' }
            $calls.Add('pause')
            if ($case -eq 'busy') { throw 'busy' }
        } {
            $calls.Add('resume')
            if ($case -eq 'failed-recovery' -or ($case -eq 'start-failed' -and $calls.Count -eq 2)) { throw 'start refused' }
        } {
            param($updated)
            $calls.Add("verify-$updated")
            if ($case -eq 'health-failed' -and $updated) { throw 'bad health' }
        } -Preview:($case -eq 'preview')
    } catch { $failure = $_.Exception.Message } finally { if ($handle) { $handle.Dispose() } }
    $success = $case -in 'upgrade','helper-only','repeat','preview'
    Assert-Result ((!$failure) -eq $success) 'result'
    Assert-Result (([IO.File]::ReadAllText($sentinel)) -eq 'unchanged') 'settings'
    for ($i=0; $i -lt 2; $i++) {
        $expect = if ($success -and $case -ne 'preview') { 'new' } else { $old[$i] }
        Assert-Result (([IO.File]::ReadAllText((Join-Path $here $files[$i]))) -eq $expect) 'wrong version'
    }
    if ($case -in 'upgrade','helper-only') {
        $saved = @(Get-ChildItem -Directory -LiteralPath $here -Filter 'before-*')
        Assert-Result ($saved.Count -eq 1 -and ($calls -join ' ') -eq 'pause resume verify-True') 'hot swap'
        for ($i=0; $i -lt 2; $i++) {
            Assert-Result (([IO.File]::ReadAllText((Join-Path $saved[0].FullName $files[$i]))) -eq $old[$i]) 'bad backup'
        }
    } elseif ($case -in 'different','absent','preview') {
        Assert-Result ($calls.Count -eq 0) 'touched processes'
    } elseif ($case -eq 'repeat') {
        Assert-Result (($calls -join ' ') -eq 'verify-True') 'repeat restarted'
    } elseif ($case -eq 'failed-recovery') {
        Assert-Result ($failure.StartsWith('Check the installation.')) 'did not report failed recovery'
    } else {
        Assert-Result ($failure.StartsWith('Previous pair restored') -and $calls[-1] -eq 'verify-False') 'no rollback'
        if ($case -eq 'locked-helper') { Assert-Result (($calls -join ' ') -eq 'pause resume verify-False') 'lock not exercised' }
    }
    Write-Output "PASS $case"
}
