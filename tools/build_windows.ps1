$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$tmp = "$root\.tmp"
New-Item -ItemType Directory -Force -Path $tmp, "$root\dist" | Out-Null
$env:TEMP = $tmp
$env:TMP = $tmp

$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$wpf = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\WPF'
$net = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319'

$sources = Get-ChildItem -Recurse "$root\windows" -Filter '*.cs' | Select-Object -ExpandProperty FullName

$commonArgs = @(
    '/nologo',
    '/target:winexe',
    '/optimize+',
    "/win32icon:$root\windows\sotto.ico",
    "/resource:$root\assets\fonts\Vazirmatn-Regular.ttf,Vazirmatn-Regular.ttf",
    "/resource:$root\assets\fonts\Vazirmatn-Medium.ttf,Vazirmatn-Medium.ttf",
    "/resource:$root\assets\fonts\Vazirmatn-Bold.ttf,Vazirmatn-Bold.ttf",
    "/r:$wpf\PresentationFramework.dll",
    "/r:$wpf\PresentationCore.dll",
    "/r:$wpf\WindowsBase.dll",
    "/r:$net\System.Xaml.dll",
    "/r:$net\System.Numerics.dll",
    "/r:$net\System.Web.Extensions.dll",
    "/r:$net\System.Drawing.dll",
    "/r:$net\System.Windows.Forms.dll",
    "/r:$net\System.Security.dll"
)

# Optional native transport plugin (set SOTTO_NATIVE_CODEC_DIR for official release builds)
$nativeDir = $env:SOTTO_NATIVE_CODEC_DIR
$rnX64 = if ($nativeDir) { Join-Path $nativeDir 'win\sotto_rn_x64.dll' } else { '' }
$rnArm64 = if ($nativeDir) { Join-Path $nativeDir 'win\sotto_rn_arm64.dll' } else { '' }
$x64Extra = @()
$arm64Extra = @()
if ($rnX64 -and (Test-Path $rnX64)) { $x64Extra += "/resource:$rnX64,sotto_codec.bin"; Write-Output "MODE: Official Release (embedding native plugin x64)" }
else { Write-Output "MODE: Open-Source Build (standard wire codec)" }
if ($rnArm64 -and (Test-Path $rnArm64)) { $arm64Extra += "/resource:$rnArm64,sotto_codec.bin" }

# 1) Windows x64
$outX64 = "$root\dist\Sotto-win-x64.exe"
& $csc @commonArgs @x64Extra '/platform:x64' "/out:$outX64" @sources
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

# 2) Windows ARM64 (AnyCPU — runs natively on Windows 11 ARM64 & x64)
$outArm64 = "$root\dist\Sotto-win-arm64.exe"
& $csc @commonArgs @arm64Extra '/platform:anycpu' "/out:$outArm64" @sources
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

# 3) SottoBridge x64 & ARM64
$bridgeX64 = "$root\dist\SottoBridge-win-x64.exe"
& $csc /nologo /target:exe /platform:x64 /optimize+ "/win32icon:$root\windows\sotto.ico" "/out:$bridgeX64" "/r:$net\System.Web.Extensions.dll" "$root\bridge\SottoBridge.cs"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$bridgeArm64 = "$root\dist\SottoBridge-win-arm64.exe"
& $csc /nologo /target:exe /platform:anycpu /optimize+ "/win32icon:$root\windows\sotto.ico" "/out:$bridgeArm64" "/r:$net\System.Web.Extensions.dll" "$root\bridge\SottoBridge.cs"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

foreach ($f in @($outX64, $outArm64, $bridgeX64, $bridgeArm64)) {
    $fi = Get-Item $f
    Write-Output "BUILT: $($fi.FullName) ($($fi.Length) bytes)"
}

$rep = "$tmp\selftest.txt"
$p = Start-Process -FilePath $outX64 -ArgumentList '--selftest', $rep -PassThru -Wait
Get-Content -Encoding UTF8 $rep
$rc = $p.ExitCode
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $tmp
exit $rc
