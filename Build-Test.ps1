param([switch]$Restore)
$ErrorActionPreference = 'Stop'
$projectRoot = $PSScriptRoot
$localTools = Join-Path (Split-Path -Parent $projectRoot) 'tools'
$localFlutter = Join-Path $localTools 'flutter'
$flutter = Join-Path $localFlutter 'bin/flutter.bat'
if (-not (Test-Path -LiteralPath $flutter)) {
    $flutter = (Get-Command flutter -ErrorAction Stop).Source
}
$cargoHome = $env:CARGO_HOME
if (-not $cargoHome) { $cargoHome = Join-Path $env:USERPROFILE '.cargo' }
$previousPath = $env:PATH
$previousToolchain = $env:RUSTUP_TOOLCHAIN
$previousGitCount = $env:GIT_CONFIG_COUNT
$gitIndex = [int]$previousGitCount
$gitKey = "GIT_CONFIG_KEY_$gitIndex"
$gitValue = "GIT_CONFIG_VALUE_$gitIndex"
$previousGitKey = [Environment]::GetEnvironmentVariable($gitKey)
$previousGitValue = [Environment]::GetEnvironmentVariable($gitValue)
Push-Location (Join-Path $projectRoot 'src')
try {
    $env:PATH = (Join-Path $cargoHome 'bin') + ';' + $env:PATH
    $rustup = Get-Command rustup.exe -ErrorAction SilentlyContinue
    if (-not $rustup) {
        $bootstrap = Join-Path $localTools 'rustup-init.exe'
        if (-not (Test-Path -LiteralPath $bootstrap)) {
            throw 'Rustup is missing. Install it or place rustup-init.exe in tools/.'
        }
        & $bootstrap -y --no-modify-path --default-host x86_64-pc-windows-msvc --default-toolchain none
        if ($LASTEXITCODE -ne 0) { throw 'Rustup installation failed.' }
        $rustup = Get-Command rustup.exe -ErrorAction Stop
    }

    $env:RUSTUP_TOOLCHAIN = '1.97.1-x86_64-pc-windows-msvc'
    $installed = & $rustup.Source toolchain list --quiet
    if ($LASTEXITCODE -ne 0) { throw 'Could not list Rust toolchains.' }
    if (-not ($installed -match "^$([regex]::Escape($env:RUSTUP_TOOLCHAIN))(\s|$)")) {
        & $rustup.Source toolchain install $env:RUSTUP_TOOLCHAIN --profile minimal
        if ($LASTEXITCODE -ne 0) { throw 'Rust MSVC toolchain installation failed.' }
    }

    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    if (Test-Path -LiteralPath $vswhere) {
        $visualStudio = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if ($visualStudio) {
            $cmake = Join-Path $visualStudio 'Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin'
            if (Test-Path -LiteralPath (Join-Path $cmake 'cmake.exe')) {
                $env:PATH = "$cmake;$env:PATH"
            }
        }
    }

    if (Test-Path -LiteralPath (Join-Path $localFlutter '.git')) {
        # Trust the bundled SDK only for this build, including Flutter's child processes.
        [Environment]::SetEnvironmentVariable($gitKey, 'safe.directory')
        [Environment]::SetEnvironmentVariable($gitValue, ($localFlutter -replace '\\', '/'))
        $env:GIT_CONFIG_COUNT = ($gitIndex + 1).ToString()
    }
    if ($Restore -or -not (Test-Path -LiteralPath '.dart_tool/package_config.json')) {
        & $flutter pub get
        if ($LASTEXITCODE -ne 0) { throw 'Dependency restore failed.' }
    }
    & $flutter build windows --release --no-pub
    if ($LASTEXITCODE -ne 0) {
        $hookLog = Get-ChildItem -LiteralPath '.dart_tool/hooks_runner/yayma' -Filter stderr.txt -Recurse -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($hookLog -and $hookLog.Length -gt 0) {
            throw "Windows build failed. Latest SOYAM build hook log: $($hookLog.FullName)"
        }
        throw 'Windows build failed.'
    }
    Write-Output ('Test executable: ' + (Join-Path $projectRoot 'src/build/windows/x64/runner/Release/soyam.exe'))
} finally {
    $env:RUSTUP_TOOLCHAIN = $previousToolchain
    $env:PATH = $previousPath
    $env:GIT_CONFIG_COUNT = $previousGitCount
    [Environment]::SetEnvironmentVariable($gitKey, $previousGitKey)
    [Environment]::SetEnvironmentVariable($gitValue, $previousGitValue)
    Pop-Location
}
