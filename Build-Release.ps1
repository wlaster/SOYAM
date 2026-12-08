param([string]$Compiler, [string]$RuntimeDirectory)
$ErrorActionPreference = 'Stop'
$projectRoot = $PSScriptRoot
& (Join-Path $PSScriptRoot 'Build-Test.ps1') -Restore
# Preserve existing packages; the packaging script requires empty output paths.
$dist = Join-Path $projectRoot 'dist'
$existing = @('soyam-windows-x64-portable', 'soyam-windows-x64-portable.zip', 'soyam-windows-setup.exe') |
    ForEach-Object { Join-Path $dist $_ } |
    Where-Object { Test-Path -LiteralPath $_ }
if ($existing.Count -gt 0) {
    $backup = Join-Path $dist ('previous-builds/' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    New-Item -ItemType Directory -Path $backup -ErrorAction Stop | Out-Null
    $resolvedDist = [IO.Path]::GetFullPath($dist).TrimEnd('\') + '\'
    foreach ($item in $existing) {
        $resolvedItem = (Resolve-Path -LiteralPath $item).Path
        if (-not $resolvedItem.StartsWith($resolvedDist, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Package path outside dist: $resolvedItem"
        }
        Move-Item -LiteralPath $resolvedItem -Destination $backup
    }
}
& (Join-Path $projectRoot 'scripts/Package-Windows.ps1') -RuntimeDirectory $RuntimeDirectory
& (Join-Path $projectRoot 'scripts/Build-Installer.ps1') -Compiler $Compiler -RuntimeDirectory $RuntimeDirectory
