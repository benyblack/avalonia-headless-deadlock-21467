#requires -Version 7
<#
.SYNOPSIS
  Loops the headless test suite under simulated low-core CPU contention until the
  Avalonia.Headless.XUnit dispatcher deadlock (#21467) reproduces, capturing a hang dump.

.DESCRIPTION
  The deadlock only appears under real CPU contention (GitHub-hosted 2-vCPU runners).
  To reproduce it on a many-core dev box we pin the whole process tree (this shell ->
  dotnet -> testhost, which inherit affinity on Windows) to a small core set and tell
  the runtime it only has that many CPUs. Then we run the suite in a loop; --blame-hang
  turns a real deadlock into a dump + non-zero exit instead of an infinite hang.

.EXAMPLE
  pwsh ./repro-loop.ps1                 # 2 cores, up to 200 iterations
  pwsh ./repro-loop.ps1 -Cores 1        # harsher contention
#>
param(
    [int]$Cores = 2,                 # logical CPUs to pin to (2 == GitHub-hosted runner)
    [int]$Iterations = 200,
    [string]$HangTimeout = '120s',
    [string]$Configuration = 'Release'
)

$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $ScriptDir

# Keep build/test daemons from holding captured pipes (mirrors nova2 build wrappers).
$env:DOTNET_CLI_USE_MSBUILD_SERVER = '0'
$env:MSBUILDDISABLENODEREUSE = '1'
$env:DOTNET_PROCESSOR_COUNT = "$Cores"      # runtime sizes ThreadPool/GC as if low-core
$env:DOTNET_gcServer = '0'

$mask = [int]((1 -shl $Cores) - 1)          # Cores=2 -> 0b11 -> CPUs 0,1
Write-Host ("Pinning process tree to {0} core(s) (affinity mask 0x{1:X})..." -f $Cores, $mask)
(Get-Process -Id $PID).ProcessorAffinity = [IntPtr]$mask

Write-Host 'Building once (Release)...'
dotnet build -c $Configuration -nodeReuse:false | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Build failed ($LASTEXITCODE)" }

for ($i = 1; $i -le $Iterations; $i++) {
    Write-Host ("===== iteration {0}/{1} =====" -f $i, $Iterations) -ForegroundColor Cyan
    $outDir = Join-Path $ScriptDir "TestResults/iter-$i"
    dotnet test -c $Configuration --no-build -nodeReuse:false `
        --blame-hang-timeout $HangTimeout --blame-hang-dump-type full `
        --results-directory $outDir | Out-Host
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        Write-Host ("!!! Non-zero exit ({0}) at iteration {1}." -f $code, $i) -ForegroundColor Red
        Write-Host ("    If this is the hang, a full dump is under: {0}" -f $outDir) -ForegroundColor Red
        Write-Host '    Open the .dmp and look for: one thread in Dispatcher.PushFrame on the' -ForegroundColor Yellow
        Write-Host '    HeadlessUnitTestSession worker, and an xUnit thread blocked in' -ForegroundColor Yellow
        Write-Host '    Task.GetResult -> SpinThenBlockingWait (AvaloniaTestCase run path).' -ForegroundColor Yellow
        exit $code
    }
}

Write-Host "Completed $Iterations iterations with no hang. Try -Cores 1 or raise the case count." -ForegroundColor Green
