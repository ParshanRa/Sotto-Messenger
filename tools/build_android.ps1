$ErrorActionPreference = 'Continue'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$and = "$root\android"
$cache = "$root\.build_cache"
$jbr = 'C:\Program Files\Android\Android Studio\jbr'
$sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
$gradle = Join-Path $env:USERPROFILE '.gradle\wrapper\dists\gradle-8.14.3-all\10utluxaxniiv4wxiphsi49nj\gradle-8.14.3\bin\gradle.bat'
$bt = "$sdk\build-tools\36.0.0"

New-Item -ItemType Directory -Force -Path "$cache\gradle_home", "$cache\tmp", "$root\dist" | Out-Null

$env:JAVA_HOME = $jbr
$env:ANDROID_HOME = $sdk
$env:ANDROID_SDK_ROOT = $sdk
$env:GRADLE_USER_HOME = "$cache\gradle_home"
$env:GRADLE_RO_DEP_CACHE = "$env:USERPROFILE\.gradle\caches"
$env:TEMP = "$cache\tmp"
$env:TMP = "$cache\tmp"
$env:JAVA_TOOL_OPTIONS = "-Djava.io.tmpdir=$cache\tmp"

Set-Location $and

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
$ksFile = "$and\sotto-release.jks"
$ksProps = "$and\keystore.properties"
if (-not (Test-Path $ksProps)) {
    $pass = $env:SOTTO_KEYSTORE_PASS
    if ([string]::IsNullOrWhiteSpace($pass)) {
        Write-Error "Missing $ksProps and SOTTO_KEYSTORE_PASS environment variable."
        exit 1
    }
    if (-not (Test-Path $ksFile)) {
        & "$jbr\bin\keytool.exe" -genkeypair -v -keystore $ksFile -alias sotto -keyalg RSA -keysize 2048 -validity 10000 -storepass $pass -keypass $pass -dname "CN=Sotto Messenger, O=Sotto, L=Tehran, C=IR" 2>&1 | Out-Null
    }
    [System.IO.File]::WriteAllText($ksProps, "storeFile=sotto-release.jks`nstorePassword=$pass`nkeyAlias=sotto`nkeyPassword=$pass`n", (New-Object System.Text.UTF8Encoding($false)))
}

& $gradle assembleRelease --no-daemon --offline 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Output '--- RETRYING ONLINE ---'
    & $gradle assembleRelease --no-daemon 2>&1
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$apkDir = "$and\app\build\outputs\apk\release"
$map = @(
    @{ Src = "app-arm64-v8a-release.apk"; Dst = "Sotto-arm64-v8a.apk" },
    @{ Src = "app-armeabi-v7a-release.apk"; Dst = "Sotto-armeabi-v7a.apk" },
    @{ Src = "app-universal-release.apk"; Dst = "Sotto-universal.apk" }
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
