# Builds the APK and stops it if C: gets too full (Windows grows its page file there).
$ErrorActionPreference = 'Continue'
$log = 'D:\Projects\MUSIC\tools\cache\apk.log'
$jdk = 'D:\Projects\MUSIC\tools\jdk17\'
$bash = 'D:/program_files/Git/bin/bash.exe'
if (-not (Test-Path $bash)) { 'Git Bash not found'; exit 3 }
Remove-Item $log -ErrorAction SilentlyContinue
$tools = 'D:\Projects\MUSIC\tools\'
if ((Get-PSDrive C).Free / 1GB -lt 3) { 'Not started: C: needs at least 3 GB free'; exit 4 }
# Stops only LOOP's own build: its JDK, and Flutter compilers working on this app.
function Stop-LoopBuild {
    Get-CimInstance Win32_Process | Where-Object {
        $_.ExecutablePath -and $_.ExecutablePath.Replace('/', '\').StartsWith($tools, [StringComparison]::OrdinalIgnoreCase) -and (
            $_.ExecutablePath.Replace('/', '\').StartsWith($jdk, [StringComparison]::OrdinalIgnoreCase) -or
            ("$($_.CommandLine)" -match 'assemble|frontend_server|gen_snapshot' -and "$($_.CommandLine)" -match 'Projects[\\/]MUSIC[\\/]app')
        )
    } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
$p = Start-Process -FilePath $bash -ArgumentList '-l', (Join-Path $PSScriptRoot 'build-apk.sh').Replace([char]92, [char]47) -PassThru -WindowStyle Hidden
$low = 99.0
$aborted = $false
while (-not $p.HasExited) {
    Start-Sleep -Seconds 3
    $free = (Get-PSDrive C).Free / 1GB
    if ($free -lt $low) { $low = $free }
    if ($free -lt 1.2) { $aborted = $true; Stop-LoopBuild }
}
Stop-LoopBuild
if (-not (Test-Path $log)) { 'Build never started'; exit 3 }
Get-Content $log -Tail 40
"Lowest C: free GB: {0:N2}  aborted: {1}" -f $low, $aborted
"C: free now GB: {0:N2}" -f ((Get-PSDrive C).Free / 1GB)
Get-ChildItem 'D:\Projects\MUSIC\app\build\app\outputs\flutter-apk' -Filter *.apk -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime | Format-List
if ($aborted) { exit 2 }
if (-not (Select-String -Path $log -Pattern 'BUILD_RC=0' -Quiet)) { exit 1 }
