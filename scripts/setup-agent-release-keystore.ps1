# Однократно: release-keystore для CI (masked variables) и локальной сборки.
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$agent = Join-Path $root "tsd-agent"
$keystore = Join-Path $agent "agent-release.keystore"
$props = Join-Path $agent "keystore.properties"
$keytool = Join-Path $env:JAVA_HOME "bin\keytool.exe"
if (-not (Test-Path $keytool)) {
    $keytool = "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe"
}
if (-not (Test-Path $keytool)) { throw "keytool не найден" }

$pass = if ($env:AGENT_KEYSTORE_PASSWORD) { $env:AGENT_KEYSTORE_PASSWORD } else { "tsd-agent-rel" }
$keypass = if ($env:AGENT_KEY_PASSWORD) { $env:AGENT_KEY_PASSWORD } else { $pass }
$alias = if ($env:AGENT_KEY_ALIAS) { $env:AGENT_KEY_ALIAS } else { "tsd-agent" }

if (-not (Test-Path $keystore)) {
    & $keytool -genkeypair -v -keystore $keystore -alias $alias -keyalg RSA -keysize 2048 -validity 10000 `
        -storepass $pass -keypass $keypass -dname "CN=Bytplast TSD Agent, OU=IT, O=Bytplast, C=RU"
    Write-Host "Создан $keystore"
}

@"
storeFile=agent-release.keystore
storePassword=$pass
keyAlias=$alias
keyPassword=$keypass
"@ | Set-Content -Path $props -Encoding UTF8

Write-Host "SHA-256 сертификата (для PMDM allowlist):"
& $keytool -list -v -keystore $keystore -alias $alias -storepass $pass | Select-String "SHA256:"

$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($keystore))
$b64File = Join-Path $env:TEMP "agent-release.keystore.b64.txt"
Set-Content -Path $b64File -Value $b64 -Encoding ASCII -NoNewline
Write-Host ""
Write-Host "GitLab CI (masked):"
Write-Host "  AGENT_KEYSTORE_B64  <= содержимое $b64File"
Write-Host "  AGENT_KEYSTORE_PASSWORD = (как в keystore.properties)"
Write-Host "  AGENT_KEY_ALIAS = $alias"
Write-Host "  AGENT_KEY_PASSWORD = (как keyPassword)"
Write-Host ""
Write-Host "После смены подписи с CI-debug на release один раз может понадобиться allowlist или ручное разрешение в Play Protect."