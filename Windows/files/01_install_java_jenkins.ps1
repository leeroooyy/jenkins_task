$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.IO.Compression.FileSystem

$work        = 'C:\jenkins-build'
$jenkinsDir  = 'C:\Jenkins'
$jenkinsHome = 'C:\ProgramData\Jenkins'
$initDir     = 'C:\ProgramData\Jenkins-init'
New-Item -Path $work -ItemType Directory -Force | Out-Null

New-Item -Path $initDir -ItemType Directory -Force | Out-Null
icacls $initDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null

$releases = Invoke-RestMethod -Uri 'https://api.github.com/repos/jenkinsci/jenkins/releases?per_page=100' -Headers @{ Accept = 'application/vnd.github+json' }
$lts = $releases | ForEach-Object { $_ } |
    Where-Object { -not $_.draft -and -not $_.prerelease -and $_.tag_name -match '^jenkins-\d+\.\d+\.\d+$' } |
    Sort-Object { [version]($_.tag_name -replace '^jenkins-', '') } -Descending |
    Select-Object -First 1
if (-not $lts) { throw 'Stable Jenkins release not found on GitHub' }
$jenkinsVersion = $lts.tag_name -replace '^jenkins-', ''
Write-Host "Latest stable (LTS) Jenkins: $jenkinsVersion"

$asset = $lts.assets | Where-Object { $_.name -eq 'jenkins.war' } | Select-Object -First 1
if ($asset) {
    $warUrl = $asset.browser_download_url
    $warSha = if ($asset.digest) { $asset.digest -replace '^sha256:', '' } else { $null }
}
else {
    $warUrl = "https://get.jenkins.io/war-stable/$jenkinsVersion/jenkins.war"
    try { $warSha = ((Invoke-WebRequest -Uri "$warUrl.sha256" -UseBasicParsing).Content -split '\s+')[0] } catch { $warSha = $null }
}
Write-Host "Downloading $warUrl"
$war = "$work\jenkins.war"
Invoke-WebRequest -Uri $warUrl -OutFile $war -UseBasicParsing
if ($warSha) {
    if ((Get-FileHash -Path $war -Algorithm SHA256).Hash -ne $warSha) { throw 'jenkins.war SHA256 mismatch' }
    Write-Host 'jenkins.war SHA256 checksum OK'
}
else { Write-Host 'WARNING: SHA256 for jenkins.war is not published, checksum skipped' }

$warDir = "$work\war"
if (Test-Path $warDir) { Remove-Item -Path $warDir -Recurse -Force }
[System.IO.Compression.ZipFile]::ExtractToDirectory($war, $warDir)
Select-String -Path "$warDir\META-INF\MANIFEST.MF" -Pattern '^(Jenkins-Version|Implementation-Version|Build-Jdk-Spec):' | ForEach-Object { $_.Line } | Write-Host

$coreJar = Get-ChildItem -Path "$warDir\WEB-INF\lib\jenkins-core-*.jar" | Sort-Object Name | Select-Object -Last 1
if (-not $coreJar) { throw 'jenkins-core jar not found in war' }
$zip = [System.IO.Compression.ZipFile]::OpenRead($coreJar.FullName)
try {
    $entry  = $zip.GetEntry('jenkins/model/Jenkins.class')
    $stream = $entry.Open()
    $header = New-Object byte[] 8
    [void]$stream.Read($header, 0, 8)
    $stream.Close()
}
finally { $zip.Dispose() }
$classMajor = $header[6] * 256 + $header[7]
$javaMajor  = $classMajor - 44
Write-Host "jenkins-core: $($coreJar.Name), class file major $classMajor -> requires Java $javaMajor"
if ($javaMajor -lt 11 -or $javaMajor -gt 40) { throw "Unexpected Java version: $javaMajor" }

$adoptium = "https://api.adoptium.net/v3/assets/latest/$javaMajor/hotspot?architecture=x64&image_type=jdk&os=windows&vendor=eclipse"
$assets   = Invoke-RestMethod -Uri $adoptium
$jdk      = $assets | Select-Object -First 1
if (-not $jdk) { throw "Temurin JDK $javaMajor for Windows x64 not found" }
Write-Host "Temurin release: $($jdk.release_name)"

$jdkZip = "$work\jdk.zip"
Invoke-WebRequest -Uri $jdk.binary.package.link -OutFile $jdkZip -UseBasicParsing
if ((Get-FileHash -Path $jdkZip -Algorithm SHA256).Hash -ne $jdk.binary.package.checksum) { throw 'JDK SHA256 mismatch' }
Write-Host 'JDK SHA256 checksum OK'

$javaDir = "C:\Java\temurin-$javaMajor"
if (Test-Path $javaDir) { Remove-Item -Path $javaDir -Recurse -Force }
New-Item -Path 'C:\Java' -ItemType Directory -Force | Out-Null
Expand-Archive -Path $jdkZip -DestinationPath "$work\jdk" -Force
$inner = Get-ChildItem -Path "$work\jdk" -Directory | Select-Object -First 1
Move-Item -Path $inner.FullName -Destination $javaDir
[Environment]::SetEnvironmentVariable('JAVA_HOME', $javaDir, 'Machine')
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
if ($machinePath -notlike "*$javaDir\bin*") {
    [Environment]::SetEnvironmentVariable('Path', "$machinePath;$javaDir\bin", 'Machine')
}

cmd /c "$javaDir\bin\java.exe -version 2>&1"

New-Item -Path $jenkinsDir  -ItemType Directory -Force | Out-Null
New-Item -Path $jenkinsHome -ItemType Directory -Force | Out-Null
Copy-Item -Path $war -Destination "$jenkinsDir\jenkins.war" -Force
icacls $jenkinsHome /grant '*S-1-5-20:(OI)(CI)M' | Out-Null
@(
    "JENKINS_VERSION=$jenkinsVersion"
    "JAVA_VERSION=$($jdk.release_name)"
) | Set-Content -Path "$jenkinsDir\VERSION" -Encoding ASCII

if (-not (Get-NetFirewallRule -DisplayName 'Jenkins 8080' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName 'Jenkins 8080' -Direction Inbound -Protocol TCP -LocalPort 8080 -Action Allow | Out-Null
}

@{
    jenkinsVersion = $jenkinsVersion
    javaMajor      = $javaMajor
    jdkRelease     = $jdk.release_name
    javaExe        = "$javaDir\bin\java.exe"
} | ConvertTo-Json | Set-Content -Path "$work\build.json" -Encoding ASCII
