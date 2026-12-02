# SHA-256 / DN подписи APK (для allowlist PMDM / Scan2Stage).
param(
    [string]$Apk = (Join-Path (Split-Path $PSScriptRoot -Parent) "tsd-agent\app\build\outputs\apk\release\app-release.apk")
)

$ErrorActionPreference = "Stop"
if (-not (Test-Path $Apk)) {
    Write-Host "Нет файла: $Apk"
    Write-Host "Соберите: cd tsd-agent; .\gradlew.bat assembleRelease"
    exit 1
}
$bt = Get-ChildItem "$env:LOCALAPPDATA\Android\Sdk\build-tools" -Directory | Sort-Object Name -Descending | Select-Object -First 1
$apksigner = Join-Path $bt.FullName "apksigner.bat"
if (-not (Test-Path $apksigner)) { throw "apksigner не найден" }
& $apksigner verify --print-certs $Apk
Write-Host ""
Write-Host "В PMDM: пакет ru.bytplast.tsdagent, отпечаток SHA-256 (без двоеточий или как принимает консоль)."