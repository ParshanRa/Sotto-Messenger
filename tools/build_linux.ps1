$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$lin = "$root\linux"
$stage = "$root\.tmp\sotto-linux"
New-Item -ItemType Directory -Force -Path "$stage\fonts", "$root\dist" | Out-Null

Copy-Item -Force "$lin\sotto-linux.mjs" "$stage\sotto-linux.mjs"
Copy-Item -Force "$lin\ui.html" "$stage\ui.html"
Copy-Item -Force "$lin\sotto.sh" "$stage\sotto.sh"
Copy-Item -Force "$lin\install-linux.sh" "$stage\install-linux.sh"
Copy-Item -Force "$root\bridge\sotto-bridge.mjs" "$stage\sotto-bridge.mjs"
Copy-Item -Force "$root\assets\brand\sotto-light.png" "$stage\sotto.png"
Copy-Item -Force "$root\assets\fonts\Vazirmatn-*.ttf" "$stage\fonts\"

# Verify syntax and run full Linux selftest
node --check "$stage\sotto-linux.mjs"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
node --check "$stage\sotto-bridge.mjs"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
node "$stage\sotto-linux.mjs" --selftest
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$outTar = "$root\dist\Sotto-linux.tar.gz"
if (Test-Path $outTar) { Remove-Item -Force $outTar }
tar -czf $outTar -C "$root\.tmp" sotto-linux
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Remove-Item -Recurse -Force "$root\.tmp\sotto-linux" -ErrorAction SilentlyContinue
$fi = Get-Item $outTar
Write-Output "BUILT: $($fi.FullName) ($($fi.Length) bytes)"
