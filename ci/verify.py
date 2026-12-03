#!/usr/bin/env python3
import hashlib
import json
import os
import re
import ssl
import subprocess
import time
import urllib.parse
import urllib.request
import uuid
from http.cookiejar import CookieJar
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APK = ROOT / "tsd-agent" / "app" / "build" / "outputs" / "apk" / "release" / "app-release.apk"
ENV_PATH = Path("/opt/tsd-portal/.env")
BASE = "https://127.0.0.1"
CONTAINER = "tsd-portal-portal-1"


def env_value(name):
    for line in ENV_PATH.read_text(encoding="utf-8").splitlines():
        if line.startswith(name + "="):
            return line.split("=", 1)[1].strip()
    raise SystemExit("в настройках портала нет " + name)


def run(command):
    result = subprocess.run(command, capture_output=True, text=True)
    return result.returncode, (result.stdout or "") + (result.stderr or "")


def health():
    ctx = ssl._create_unverified_context()
    for _ in range(12):
        try:
            with urllib.request.urlopen(BASE + "/health", context=ctx, timeout=10) as response:
                body = response.read().decode("utf-8", "replace")
            if '"ok":true' in body.replace(" ", ""):
                print("health ok")
                return
        except Exception:
            pass
        time.sleep(5)
    raise SystemExit("портал не ответил на /health")


def image_revision():
    code, text = run([
        "docker", "inspect", "--format",
        '{{ index .Config.Labels "org.opencontainers.image.revision" }}',
        CONTAINER,
    ])
    revision = text.strip()
    expected = os.environ.get("CI_COMMIT_SHA", "")
    print("image", revision)
    if code != 0 or not expected or revision != expected:
        raise SystemExit("метка образа не совпала с коммитом")


def apk_identity():
    tools = sorted(Path("/opt/android-sdk/build-tools").glob("*/aapt"))
    if not tools:
        raise SystemExit("aapt не найден")
    code, text = run([str(tools[-1]), "dump", "badging", str(APK)])
    name = re.search(r"versionName='([^']+)'", text)
    number = re.search(r"versionCode='([^']+)'", text)
    if not name or not number:
        raise SystemExit("из APK не прочиталась версия")
    print("apk", name.group(1), number.group(1))
    return name.group(1), int(number.group(1))


def digest_of(blob):
    return hashlib.sha256(blob).hexdigest()


def signer_of(apk_path):
    tools = sorted(Path("/opt/android-sdk/build-tools").glob("*/apksigner"))
    if not tools:
        raise SystemExit("apksigner не найден")
    code, text = run([str(tools[-1]), "verify", "--print-certs", str(apk_path)])
    match = re.search(r"certificate SHA-256 digest: ([0-9a-fA-F]+)", text)
    if code != 0 or not match:
        raise SystemExit("у пакета каталога не читается подпись")
    return match.group(1).lower()


def portal_signer():
    store = Path("/opt/tsd-portal/data/secrets/portal.keystore")
    alias = env_value("Portal__SigningKeyAlias")
    password = env_value("Portal__SigningStorePassword")
    keytool = "/usr/lib/jvm/java-17-openjdk-amd64/bin/keytool"
    code, text = run([keytool, "-list", "-keystore", str(store), "-storepass", password, "-alias", alias])
    match = re.search(r"SHA-256:\s*([0-9A-Fa-f:]+)", text)
    if code != 0 or not match:
        raise SystemExit("не прочитался ключ портала")
    return match.group(1).replace(":", "").lower()


def token_from(page):
    match = re.search(r'name="__RequestVerificationToken"[^>]*value="([^"]+)"', page)
    if not match:
        match = re.search(r'value="([^"]+)"[^>]*name="__RequestVerificationToken"', page)
    if not match:
        raise SystemExit("нет маркера формы")
    return match.group(1)


def opener():
    ctx = ssl._create_unverified_context()
    return urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(CookieJar()),
        urllib.request.HTTPSHandler(context=ctx),
    )


def request(op, url, data=None, headers=None):
    req = urllib.request.Request(url, data=data, headers=headers or {})
    with op.open(req, timeout=180) as response:
        return response.status, response.read().decode("utf-8", "replace")


def multipart(fields, filename, content):
    boundary = "----tsd" + uuid.uuid4().hex
    chunks = []
    for name, value in fields.items():
        chunks.append(
            f"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n".encode("utf-8")
        )
    chunks.append(
        f"--{boundary}\r\nContent-Disposition: form-data; name=\"apk\"; filename=\"{filename}\"\r\n"
        f"Content-Type: application/vnd.android.package-archive\r\n\r\n".encode("utf-8")
    )
    chunks.append(content)
    chunks.append(f"\r\n--{boundary}--\r\n".encode("utf-8"))
    body = b"".join(chunks)
    header = {"Content-Type": "multipart/form-data; boundary=" + boundary}
    return body, header


def publish(version_name):
    password = env_value("Portal__AdminPassword")
    login = env_value("Portal__AdminLogin") or "admin"
    op = opener()
    _, page = request(op, BASE + "/login")
    _, logged = request(op, BASE + "/login", data=urllib.parse.urlencode({
        "login": login,
        "password": password,
        "__RequestVerificationToken": token_from(page),
    }).encode("utf-8"), headers={"Content-Type": "application/x-www-form-urlencoded"})
    if 'name="password"' in logged and "Каталог" not in logged:
        raise SystemExit("вход в портал не выполнен")
    _, catalog = request(op, BASE + "/catalog")
    body, headers = multipart(
        {"title": "Агент ТСД", "__RequestVerificationToken": token_from(catalog)},
        "app-release.apk",
        APK.read_bytes(),
    )
    _, uploaded = request(op, BASE + "/catalog?handler=Upload", data=body, headers=headers)
    if "Пакет добавлен" not in uploaded and version_name not in uploaded:
        raise SystemExit("каталог не принял APK")
    _, raw = request(op, BASE + "/store/catalog.json")
    return json.loads(raw)


def main():
    if not APK.is_file():
        raise SystemExit("APK сборки нет")
    health()
    image_revision()
    version_name, version_code = apk_identity()
    catalog = publish(version_name)
    item = next((row for row in catalog.get("items", []) if row.get("packageName") == "ru.bytplast.tsdagent"), None)
    if item is None:
        raise SystemExit("в каталоге нет агента")
    print("catalog", item.get("versionName"), item.get("versionCode"), item.get("sha256"))
    if item.get("versionName") != version_name or int(item.get("versionCode")) != version_code:
        raise SystemExit("каталог расходится со собранным APK")
    path = urllib.parse.urlparse(item.get("url") or "").path
    if not path:
        raise SystemExit("у версии каталога нет файла")
    req = urllib.request.Request(BASE + path)
    ctx = ssl._create_unverified_context()
    with urllib.request.urlopen(req, context=ctx, timeout=180) as response:
        blob = response.read()
    digest = digest_of(blob)
    if digest != item.get("sha256"):
        raise SystemExit("хеш файла каталога не совпал с записью")
    stored = Path("/tmp/tsd-catalog-agent.apk")
    stored.write_bytes(blob)
    if signer_of(stored) != portal_signer():
        raise SystemExit("пакет каталога подписан не ключом портала")
    print("verify ok")


if __name__ == "__main__":
    main()
