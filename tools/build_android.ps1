$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$and = "$root\android"
$cache = "$root\.build_cache"
$jbr = 'C:\Program Files\Android\Android Studio\jbr'
$sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
$bt = "$sdk\build-tools\36.0.0"

New-Item -ItemType Directory -Force -Path "$cache\gradle_home", "$cache\tmp", "$root\dist" | Out-Null

$env:JAVA_HOME = $jbr
$env:ANDROID_HOME = $sdk
$env:ANDROID_SDK_ROOT = $sdk
$env:GRADLE_USER_HOME = "$cache\gradle_home"
$env:TEMP = "$cache\tmp"
$env:TMP = "$cache\tmp"
$env:PUB_CACHE = "H:\flutter\.pub-cache"
$env:Path = "H:\flutter\bin;" + $env:Path

Set-Location $root

# Optional native transport plugin (set SOTTO_NATIVE_CODEC_DIR for official release builds)
$nativeDir = $env:SOTTO_NATIVE_CODEC_DIR
$rnJniSrc = if ($nativeDir) { Join-Path $nativeDir 'jniLibs' } else { '' }
$rnJniDst = "$and\app\src\main\jniLibs"
$stagedNative = $false
if ($rnJniSrc -and (Test-Path $rnJniSrc)) {
    Write-Output "MODE: Official Release (staging native plugin libraries)"
    if (Test-Path $rnJniDst) { Remove-Item -Recurse -Force $rnJniDst }
    Copy-Item -Recurse -Force $rnJniSrc $rnJniDst
    $stagedNative = $true
} else {
    Write-Output "MODE: Open-Source Build (standard wire codec)"
}

try {
    & flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    & flutter build apk --release --target-platform android-arm,android-arm64
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    $apkDir = "$root\build\app\outputs\flutter-apk"
    $map = @(
        @{ Src = "app-arm64-v8a-release.apk"; Dst = "Sotto-arm64-v8a.apk" },
        @{ Src = "app-armeabi-v7a-release.apk"; Dst = "Sotto-armeabi-v7a.apk" },
        @{ Src = "app-release.apk"; Dst = "Sotto-universal.apk" }
    )

    foreach ($item in $map) {
        $srcPath = Join-Path $apkDir $item.Src
        $dstPath = Join-Path "$root\dist" $item.Dst
        if (-not (Test-Path $srcPath)) {
            Write-Error "Expected APK not found: $srcPath"
            exit 1
        }
        Copy-Item -Force $srcPath $dstPath
        Write-Output ("=== APKSIGNER VERIFY: " + $item.Dst + " ===")
        & "$bt\apksigner.bat" verify --verbose $dstPath 2>&1 | Select-String "Verifies|v2 scheme|v3 scheme"
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        $fi = Get-Item $dstPath
        Write-Output "BUILT: $($fi.FullName) ($($fi.Length) bytes)"
    }
} finally {
    if ($stagedNative -and (Test-Path $rnJniDst)) {
        Remove-Item -Recurse -Force $rnJniDst -ErrorAction SilentlyContinue
    }
}
