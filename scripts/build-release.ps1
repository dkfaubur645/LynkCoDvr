# LynkCoDvr Release build script (ASCII only for Windows PowerShell 5.1 compatibility)
#
# Why a mirror build:
#   hvigor validates the project path against [A-Za-z0-9-_.()@ space] and rejects
#   the workspace path "E:\code\Link&coRecord" because it contains '&'.
#   So the source stays in the workspace and is mirrored to a safe path
#   "E:\code\LynkCoDvrBuild" for building; the HAP is copied back to .\dist.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-release.ps1
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-release.ps1 -Install
#
param(
    [switch]$Install,
    [string]$Device = "4YM0225610000333"
)
$ErrorActionPreference = "Stop"

$src    = "E:\code\Link&coRecord\LynkCoDvr"
$mirror = "E:\code\LynkCoDvrBuild"
$hdc    = "C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
$cli    = "C:\Users\JetEcho\AppData\Roaming\npm\devecocli.cmd"
$tmp    = $env:TEMP

# 0) stop hvigor daemons that may lock the mirror directory
Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -match 'hvigor' -and $_.Name -match 'node|java' } |
    ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop } catch {} }

# 1) if the mirror project already has a DevEco auto-signing config, import it
if (Test-Path -LiteralPath "$mirror\build-profile.json5") {
    $m = Get-Content -LiteralPath "$mirror\build-profile.json5" -Raw
    if ($m -match '"signingConfigs"\s*:\s*\[\s*\{') {
        Copy-Item -LiteralPath "$mirror\build-profile.json5" -Destination "$src\build-profile.json5" -Force
        Write-Host "[sign] imported signingConfigs from mirror project"
    }
}

# 2) sync source -> mirror
robocopy $src $mirror /MIR /R:2 /W:1 /XD build .hvigor oh_modules node_modules .idea /XF *.log /NFL /NDL /NJH /NJS /NP > "$tmp\dvr-robocopy.log" 2>&1
Write-Host "[sync] $src -> $mirror"

# 3) Release build. NOTE: do NOT use "Start-Process -Wait" here: devecocli keeps a
#    hvigor daemon alive, so waiting on the child process can block forever on some
#    shells. Launch it, then poll the log for completion/error.
$buildLog = "$tmp\dvr-build.log"
$buildErr = "$tmp\dvr-build.err"
Remove-Item -LiteralPath $buildLog, $buildErr -ErrorAction SilentlyContinue
$proc = Start-Process -FilePath $cli -ArgumentList @("build", "--build-mode", "release") `
    -WorkingDirectory $mirror -NoNewWindow -PassThru `
    -RedirectStandardOutput $buildLog -RedirectStandardError $buildErr
$deadline = (Get-Date).AddMinutes(10)
$state = "running"
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 2
    if (Test-Path -LiteralPath $buildLog) {
        $t = Get-Content -LiteralPath $buildLog -Raw -ErrorAction SilentlyContinue
        if ($t -match 'Build completed successfully') { $state = "ok"; break }
        if ($t -match 'BUILD FAILED|Build failed|ERROR:') { $state = "fail"; break }
    }
    if ($proc.HasExited) {
        Start-Sleep -Seconds 2
        if (Test-Path -LiteralPath $buildLog) {
            $t = Get-Content -LiteralPath $buildLog -Raw -ErrorAction SilentlyContinue
            if ($t -match 'Build completed successfully') { $state = "ok" } elseif ($t -match 'BUILD FAILED|Build failed|ERROR:') { $state = "fail" } else { $state = "exit" }
        }
        break
    }
}
if (-not $proc.HasExited) { try { Stop-Process -Id $proc.Id -Force -ErrorAction Stop } catch {} }
Write-Host "[build] state: $state"
if (Test-Path -LiteralPath $buildLog) { Get-Content -LiteralPath $buildLog -Tail 15 | Write-Host }
if (Test-Path -LiteralPath $buildErr) {
    $errText = Get-Content -LiteralPath $buildErr -Raw
    if ($errText -and $errText.Trim().Length -gt 0) { Write-Host $errText }
}
if ($state -ne "ok") { throw "Release build did not complete successfully (state: $state)" }

# 4) collect HAP and copy back to workspace dist\
$outDir = "$mirror\entry\build\default\outputs\default"
$hap = Get-ChildItem -LiteralPath $outDir -Filter "*-signed.hap" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $hap) {
    $hap = Get-ChildItem -LiteralPath $outDir -Filter "*.hap" -ErrorAction SilentlyContinue | Select-Object -First 1
}
if (-not $hap) { throw "HAP not found in $outDir" }
New-Item -ItemType Directory -Path "$src\dist" -Force | Out-Null
Copy-Item -LiteralPath $hap.FullName -Destination "$src\dist\$($hap.Name)" -Force
Write-Host "[ok] $($hap.Name) -> $src\dist"

# 5) optional install
if ($Install) {
    Write-Host "[install] hdc -t $Device install -r $($hap.FullName)"
    & $hdc -t $Device install -r $hap.FullName 2>&1 | Write-Host
}

# 6) stop hvigor daemons so the calling terminal/tool does not linger
Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -match 'hvigor' -and $_.Name -match 'node|java' } |
    ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop } catch {} }
