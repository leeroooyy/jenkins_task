$ErrorActionPreference = 'Stop'

$work     = 'C:\jenkins-build'
$testHome = "$work\home"
$build    = Get-Content -Path "$work\build.json" -Raw | ConvertFrom-Json

if (Test-Path $testHome) { Remove-Item -Path $testHome -Recurse -Force }
New-Item -Path $testHome -ItemType Directory -Force | Out-Null

$proc = Start-Process -FilePath $build.javaExe -PassThru -NoNewWindow `
            -ArgumentList "-DJENKINS_HOME=$testHome", '-Djava.awt.headless=true', '-jar', 'C:\Jenkins\jenkins.war', '--httpPort=8080' `
            -RedirectStandardOutput "$work\verify.out" -RedirectStandardError "$work\verify.err"

$ready = $false
for ($i = 1; $i -le 60; $i++) {
    Start-Sleep -Seconds 5
    if (Select-String -Path "$work\verify.out", "$work\verify.err" -Pattern 'Jenkins is fully up and running' -Quiet -ErrorAction SilentlyContinue) { $ready = $true; break }
    if ($proc.HasExited) { Write-Host 'Jenkins process exited'; break }
    Write-Host "Waiting for Jenkins... ($i/60)"
}
if (-not $ready) {
    Get-Content -Path "$work\verify.err" -Tail 60 -ErrorAction SilentlyContinue | Write-Host
    throw 'Jenkins did not start'
}

$listen = Get-NetTCPConnection -State Listen -LocalPort 8080 -ErrorAction SilentlyContinue
if (-not $listen) { throw 'Port 8080 is not listening' }
$resp = Invoke-WebRequest -Uri 'http://127.0.0.1:8080/login' -UseBasicParsing
$xJenkins = $resp.Headers['X-Jenkins']
Write-Host "HTTP $($resp.StatusCode), X-Jenkins: $xJenkins"
if ($resp.StatusCode -ne 200) { throw 'Jenkins /login is not available' }
if ($xJenkins -ne $build.jenkinsVersion) { throw "Unexpected Jenkins version: $xJenkins" }
$secret = "$testHome\secrets\initialAdminPassword"
if (-not (Test-Path $secret)) { throw 'initialAdminPassword was not generated' }
Write-Host "initialAdminPassword generated ($((Get-Item $secret).Length) bytes)"

Stop-Process -Id $proc.Id -Force
$proc.WaitForExit(60000) | Out-Null
Start-Sleep -Seconds 3
Remove-Item -Path $testHome -Recurse -Force
if (Test-Path 'C:\ProgramData\Jenkins\secrets') { throw 'JENKINS_HOME must be empty in the image' }

Write-Host "BUILD_SUMMARY jenkins=$($build.jenkinsVersion) java=$($build.jdkRelease)"
