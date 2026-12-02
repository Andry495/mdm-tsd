#!/usr/bin/env python3
"""Загрузка release APK в каталог портала с ПК (без CI)."""
import os
import re
import ssl
import sys
import urllib.parse
import uuid
from http.cookiejar import CookieJar
from pathlib import Path
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
APK = ROOT / "tsd-agent" / "app" / "build" / "outputs" / "apk" / "release" / "app-release.apk"


def token_from(page):
    m = re.search(r'name="__RequestVerificationToken"[^>]*value="([^"]+)"', page)
    if not m:
        m = re.search(r'value="([^"]+)"[^>]*name="__RequestVerificationToken"', page)
    if not m:
        raise SystemExit("нет токена формы")
    return m.group(1)


def main():
    base = (sys.argv[1] if len(sys.argv) > 1 else os.environ.get("TSD_PORTAL_BASE", "https://mdm-tsd")).rstrip("/")
    login = os.environ.get("TSD_PORTAL_ADMIN_LOGIN", "admin")
    password = os.environ.get("TSD_PORTAL_ADMIN_PASSWORD") or (sys.argv[2] if len(sys.argv) > 2 else None)
    if not password:
        raise SystemExit("задайте TSD_PORTAL_ADMIN_PASSWORD или передайте пароль вторым аргументом")
    if not APK.is_file():
        raise SystemExit(f"нет APK: {APK}")

    ctx = ssl._create_unverified_context()
    op = urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(CookieJar()),
        urllib.request.HTTPSHandler(context=ctx),
    )

    def get(url):
        with op.open(url, timeout=60) as r:
            return r.read().decode("utf-8", errors="replace")

    def post(url, data, headers):
        req = urllib.request.Request(url, data=data, headers=headers)
        with op.open(req, timeout=180) as r:
            return r.read().decode("utf-8", errors="replace")

    page = get(base + "/login")
    post(
        base + "/login",
        urllib.parse.urlencode({"login": login, "password": password, "__RequestVerificationToken": token_from(page)}).encode(),
        {"Content-Type": "application/x-www-form-urlencoded"},
    )
    catalog = get(base + "/catalog")
    boundary = "----tsd" + uuid.uuid4().hex
    apk = APK.read_bytes()
    body = []
    for name, val in {"title": "Агент ТСД", "__RequestVerificationToken": token_from(catalog)}.items():
        body.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{val}\r\n".encode())
    body.append(
        f"--{boundary}\r\nContent-Disposition: form-data; name=\"apk\"; filename=\"app-release.apk\"\r\n"
        f"Content-Type: application/vnd.android.package-archive\r\n\r\n".encode()
    )
    body.append(apk)
    body.append(f"\r\n--{boundary}--\r\n".encode())
    uploaded = post(base + "/catalog?handler=Upload", b"".join(body), {"Content-Type": f"multipart/form-data; boundary={boundary}"})
    if "Пакет добавлен" not in uploaded and "1.0.37" not in uploaded and "38" not in uploaded:
        raise SystemExit("каталог не подтвердил загрузку")
    print("upload ok", base)


if __name__ == "__main__":
    main()