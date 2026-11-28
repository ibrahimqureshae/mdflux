# Build the Windows Full archive and optionally its NSIS installer.
param([switch]$NoBuild, [string]$UvPath = "", [switch]$Installer, [switch]$VerifyArchive)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "windows\portable-common.ps1")
$root = Split-Path -Parent $PSScriptRoot
$appDir = Join-Path $root "app"
$tauriDir = Join-Path $appDir "src-tauri"
$sidecarDir = Join-Path $tauriDir "resources\sidecar"
$releaseDir = Join-Path $tauriDir "target\release"
$distDir = Join-Path $root "dist"
$fullLock = Join-Path $sidecarDir "requirements-full.lock"

if (-not $NoBuild) {
    Push-Location $appDir
    try { npm.cmd run tauri build -- --no-bundle; if ($LASTEXITCODE -ne 0) { throw "Application build failed." } } finally { Pop-Location }
}

$exe = Join-Path $releaseDir "app.exe"
if (-not (Test-Path -LiteralPath $exe)) { throw "Release executable not found at $exe" }
if (-not $UvPath) { $uvCommand = Get-Command uv -ErrorAction SilentlyContinue; if ($uvCommand) { $UvPath = $uvCommand.Source } }
if (-not $UvPath -or -not (Test-Path -LiteralPath $UvPath)) { throw "uv was not found. Install uv or pass -UvPath C:\\path\\to\\uv.exe" }

$managedPython = & $UvPath python find --managed-python 3.12
if ($LASTEXITCODE -ne 0 -or -not $managedPython) {
    & $UvPath python install 3.12
    if ($LASTEXITCODE -ne 0) { throw "Python 3.12 installation for the Full runtime failed." }
    $managedPython = & $UvPath python find --managed-python 3.12
}
if ($LASTEXITCODE -ne 0 -or -not $managedPython -or -not (Test-Path -LiteralPath $managedPython)) {
    throw "A managed Python 3.12 runtime could not be located after installation."
}
$pythonRoot = Split-Path -Parent $managedPython
$metadata = Get-MDFluxBuildMetadata -RepositoryRoot $root -TauriDirectory $tauriDir -FullLock $fullLock

New-Item -ItemType Directory -Force -Path $distDir | Out-Null
$stage = Assert-SafeStagePath -DistDirectory $distDir -StageDirectory (Join-Path $distDir "_portable_full_stage")
$buildStage = Assert-SafeStagePath -DistDirectory $distDir -StageDirectory (Join-Path $distDir "_pyinstaller_build_stage")
$zip = Join-Path $distDir "MDFlux_$($metadata.Version)_windows_x64_full.zip"
$setup = Join-Path $distDir "MDFlux_$($metadata.Version)_windows_x64_full-setup.exe"
Remove-SafeStageDirectory -DistDirectory $distDir -StageDirectory $stage
Remove-SafeStageDirectory -DistDirectory $distDir -StageDirectory $buildStage
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
try {
    Copy-WindowsPortablePayload -RepositoryRoot $root -Executable $exe -SidecarDirectory $sidecarDir -Stage $stage
    New-Item -ItemType Directory -Path $buildStage | Out-Null
    $venv = Join-Path $buildStage "venv"
    & $UvPath venv --python $managedPython $venv
    if ($LASTEXITCODE -ne 0) { throw "PyInstaller build environment creation failed." }
    $buildPython = Join-Path $venv "Scripts\python.exe"
    $buildLock = Join-Path $PSScriptRoot "windows\requirements-pyinstaller.lock"
    & $UvPath pip install --link-mode copy --python $buildPython --require-hashes -r $fullLock -r $buildLock
    if ($LASTEXITCODE -ne 0) { throw "PyInstaller build dependency installation failed." }

    & $buildPython -m PyInstaller --onedir --noupx --noconfirm --name mdflux-sidecar --exclude-module tkinter `
        --distpath $buildStage --workpath (Join-Path $buildStage "work") --specpath $buildStage --paths $sidecarDir `
        --collect-all rapidocr --collect-data magika --collect-data faster_whisper --collect-binaries ctranslate2 `
        --copy-metadata markitdown (Join-Path $PSScriptRoot "windows\frozen-sidecar.py")
    if ($LASTEXITCODE -ne 0) { throw "PyInstaller failed to build the Full sidecar." }

    $runtime = Join-Path $stage "resources\runtime"
    Copy-Item -LiteralPath (Join-Path $buildStage "mdflux-sidecar") -Destination $runtime -Recurse
    Copy-Item -LiteralPath (Join-Path $pythonRoot "LICENSE.txt") -Destination $runtime

    # ONNX Runtime needs a matched VC++ runtime. PyInstaller can collect DLLs from different toolsets.
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($LASTEXITCODE -ne 0 -or -not $vs) { throw "Visual Studio C++ Build Tools are required for the Full bundle." }
    $crt = Get-ChildItem -Path (Join-Path $vs "VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT") -Directory |
        Sort-Object { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1
    if (-not $crt) { throw "The Visual Studio x64 C++ Redistributable directory is missing." }
    foreach ($dll in @("msvcp140.dll", "msvcp140_1.dll", "vcruntime140.dll", "vcruntime140_1.dll")) {
        Copy-Item -LiteralPath (Join-Path $crt.FullName $dll) -Destination (Join-Path $runtime "_internal") -Force
    }

    $runtimeSidecar = Join-Path $runtime "mdflux-sidecar.exe"
    & $runtimeSidecar --check-imports
    if ($LASTEXITCODE -ne 0) { throw "Bundled runtime smoke test failed." }
    $pythonVersion = & $runtimeSidecar --version
    if ($LASTEXITCODE -ne 0 -or $pythonVersion -notmatch '^3\.12\.') { throw "Bundled runtime must be Python 3.12; found $pythonVersion" }
    Write-EditionManifest -ResourcesDirectory (Join-Path $stage "resources") -Edition "full" -Metadata $metadata -PythonVersion $pythonVersion
    Write-WindowsPortableSizes -Stage $stage
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -CompressionLevel Optimal
    if ($VerifyArchive) {
        Push-Location $root
        try {
            & $buildPython -m tools.release --archive $zip --platform windows-x64 --edition full --app-smoke `
                --json-out (Join-Path $distDir "verification-windows-x64-full.json") |
                Tee-Object -FilePath (Join-Path $distDir "verification-windows-x64-full.txt")
            if ($LASTEXITCODE -ne 0) { throw "Windows Full archive verification failed." }
        } finally { Pop-Location }
    } else {
        Test-WindowsPortableArchive -Zip $zip -DistDirectory $distDir -Edition "full"
    }
    if ($Installer) {
        $resourceMap = @{ (Join-Path $stage "resources") = "resources" }
        foreach ($file in @("LICENSE", "NOTICE", "THIRD-PARTY-LICENSES.md")) {
            $resourceMap[(Join-Path $stage $file)] = $file
        }
        $config = @{
            bundle = @{
                active = $true
                resources = $resourceMap
                windows = @{ nsis = @{ compression = "lzma" } }
            }
        } | ConvertTo-Json -Depth 6
        $configPath = Join-Path $stage "nsis.json"
        [IO.File]::WriteAllText($configPath, $config)
        Push-Location $appDir
        try {
            npm.cmd run tauri bundle -- --bundles nsis --config $configPath --ci
            if ($LASTEXITCODE -ne 0) { throw "Windows Full installer build failed." }
        } finally { Pop-Location }
        $bundle = Join-Path $releaseDir "bundle\nsis\MDFlux_$($metadata.Version)_x64-setup.exe"
        Copy-Item -LiteralPath $bundle -Destination $setup -Force
        Write-Host "Full installer: $setup ($((Get-Item -LiteralPath $setup).Length) bytes)"
    }
} finally {
    Remove-SafeStageDirectory -DistDirectory $distDir -StageDirectory $stage
    Remove-SafeStageDirectory -DistDirectory $distDir -StageDirectory $buildStage
}
$size = [math]::Round((Get-Item -LiteralPath $zip).Length / 1MB, 1)
Write-Host "Full portable build: $zip ($size MB)"
