# 把 shared/ 的实现同步到各个壳工程的 Shared/
# 用法：pwsh -File tools/sync.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$shared = Join-Path $root 'shared'

foreach ($shell in @('diag', 'clean')) {
    $dest = Join-Path $root "$shell/Shared"
    if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    Copy-Item (Join-Path $shared '*.h') $dest -Force
    Copy-Item (Join-Path $shared '*.m') $dest -Force
    $n = (Get-ChildItem $dest).Count
    Write-Output "sync -> $shell/Shared ($n files)"
}
