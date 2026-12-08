param([string]$RuntimeDirectory)
$ErrorActionPreference = 'Stop'
$required = @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')

if (-not $RuntimeDirectory) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    if (Test-Path -LiteralPath $vswhere) {
        $installations = & $vswhere -all -products '*' -property installationPath
        $RuntimeDirectory = $installations | ForEach-Object {
            Get-ChildItem -Path (Join-Path $_ 'VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT') -Directory -ErrorAction SilentlyContinue
        } | Where-Object {
            $directory = $_.FullName
            -not ($required | Where-Object { -not (Test-Path -LiteralPath (Join-Path $directory $_) -PathType Leaf) })
        } | Sort-Object { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1 -ExpandProperty FullName
    }
}

if (-not $RuntimeDirectory) { throw 'MSVC x64 redistributable runtime not found. Specify -RuntimeDirectory.' }
foreach ($dll in $required) {
    if (-not (Test-Path -LiteralPath (Join-Path $RuntimeDirectory $dll) -PathType Leaf)) {
        throw "MSVC x64 runtime missing from ${RuntimeDirectory}: $dll"
    }
}
(Resolve-Path -LiteralPath $RuntimeDirectory).Path
