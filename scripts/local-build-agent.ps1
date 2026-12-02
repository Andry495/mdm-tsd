# Сборка release и выкладка в каталог портала (без лишних коммитов).
param(
    [string]$PortalBase = "https://mdm-tsd",
    [string]$AdminLogin = "admin",
    [string]$AdminPassword = $env:TSD_PORTAL_ADMIN_PASSWORD
)

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
if (-not (Test-Path (Join-Path $root "tsd-agent\gradlew.bat"))) {
    throw "Не найден tsd-agent в $root"
}
$agent = Join-Path $root "tsd-agent"
$keystore = Join-Path $agent "agent-release.keystore"
$props = Join-Path $agent "keystore.properties"

if (-not (Test-Path $keystore)) {
    $pass = if ($env:AGENT_KEYSTORE_PASSWORD) { $env:AGENT_KEYSTORE_PASSWORD } else { "tsd-agent-rel" }
    $keypass = if ($env:AGENT_KEY_PASSWORD) { $env:AGENT_KEY_PASSWORD } else { $pass }
    $dname = "CN=Bytplast TSD Agent, OU=IT, O=Bytplast, C=RU"
    keytool -genkeypair -v -keystore $keystore -alias tsd-agent -keyalg RSA -keysize 2048 -validity 10000 `
        -storepass $pass -keypass $keypass -dname $dname
}

if (-not (Test-Path $props)) {
    $pass = if ($env:AGENT_KEYSTORE_PASSWORD) { $env:AGENT_KEYSTORE_PASSWORD } else { "tsd-agent-rel" }
    $keypass = if ($env:AGENT_KEY_PASSWORD) { $env:AGENT_KEY_PASSWORD } else { $pass }
    @"
storeFile=agent-release.keystore
storePassword=$pass
keyAlias=tsd-agent
keyPassword=$keypass
"@ | Set-Content -Path $props -Encoding UTF8
}

$env:JAVA_HOME = if ($env:JAVA_HOME) { $env:JAVA_HOME } else { "C:\Program Files\Android\Android Studio\jbr" }
Push-Location $agent
& .\gradlew.bat assembleRelease --no-daemon -q
Pop-Location

$apk = Join-Path $agent "app\build\outputs\apk\release\app-release.apk"
if (-not (Test-Path $apk)) { throw "APK не собрался" }
Write-Host "APK:" $apk

if (-not $AdminPassword) {
    Write-Host "Задайте TSD_PORTAL_ADMIN_PASSWORD для загрузки в каталог или загрузите APK вручную на $PortalBase/catalog"
    exit 0
}

# Загрузка через Python (как verify.py), вызов на сервере портала предпочтительнее
$py = @'
import sys, urllib.parse, ssl, re, uuid
from pathlib import Path
from http.cookiejar import CookieJar
import urllib.request

base, login, password, apk_path = sys.argv[1:5]
ctx = ssl._create_unverified_context()
opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(CookieJar()), urllib.request.HTTPSHandler(context=ctx))

def get(url):
    with opener.open(url, timeout=60) as r:
        return r.read().decode("utf-8", errors="replace")

def post(url, data, headers):
    req = urllib.request.Request(url, data=data, headers=headers)
    with opener.open(req, timeout=180) as r:
        return r.read().decode("utf-8", errors="replace")

def token(page):
    m = re.search(r'name="__RequestVerificationToken"[^>]*value="([^"]+)"', page)
    if not m:
        m = re.search(r'value="([^"]+)"[^>]*name="__RequestVerificationToken"', page)
    if not m:
        raise SystemExit("нет токена формы")
    return m.group(1)

page = get(base + "/login")
post(base + "/login", urllib.parse.urlencode({"login": login, "password": password, "__RequestVerificationToken": token(page)}).encode(), {"Content-Type": "application/x-www-form-urlencoded"})
catalog = get(base + "/catalog")
boundary = "----tsd" + uuid.uuid4().hex
apk = Path(apk_path).read_bytes()
body = []
for name, val in {"title": "Агент ТСД", "__RequestVerificationToken": token(catalog)}.items():
    body.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{val}\r\n".encode())
body.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"apk\"; filename=\"app-release.apk\"\r\nContent-Type: application/vnd.android.package-archive\r\n\r\n".encode())
body.append(apk)
body.append(f"\r\n--{boundary}--\r\n".encode())
data = b"".join(body)
post(base + "/catalog?handler=Upload", data, {"Content-Type": f"multipart/form-data; boundary={boundary}"})
print("catalog upload ok")
'@

$tmp = Join-Path $env:TEMP "tsd-upload-catalog.py"
Set-Content $tmp $py -Encoding UTF8
python $tmp $PortalBase $AdminLogin $AdminPassword $apk
Remove-Item $tmp -ErrorAction SilentlyContinue