# Compare against the NetworkBuffer.cs from a trusted earlier source tree.
param([Parameter(Mandatory = $true)][string]$Previous)
$ErrorActionPreference = 'Stop'
$source = Join-Path (Split-Path $PSScriptRoot) 'sync'
$out = Join-Path $env:TEMP ('oscsync-compare-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $out
$before = Join-Path $out 'Earlier.cs'
$original = [IO.File]::ReadAllText((Get-Item -LiteralPath $Previous).FullName)
[IO.File]::WriteAllText($before, $original.Replace('NetworkBuffer', 'Earlier'))
$exe = Join-Path $out 'BufferComparison.exe'
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /optimize /codepage:65001 /target:exe /platform:x64 "/out:$exe" $before "$source\Ring.cs" "$source\NetworkBuffer.cs" "$PSScriptRoot\BufferComparison.cs"
if ($LASTEXITCODE -ne 0) { throw 'Buffer comparison build failed' }
& $exe
if ($LASTEXITCODE -ne 0) { throw 'Buffer comparison found regressions' }
