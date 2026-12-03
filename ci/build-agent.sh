#!/bin/bash
set -euo pipefail
if [ "$(id -u)" -ne 0 ]; then
  echo "раннер должен собирать агента от root"
  exit 1
fi
free_kb="$(df -Pk / | awk 'NR==2 {print $4}')"
if [ "$free_kb" -lt 2000000 ]; then
  echo "на диске меньше 2 ГБ свободно, сборка агента остановлена"
  df -h /
  exit 1
fi
export DEBIAN_FRONTEND=noninteractive
if [ ! -x /usr/lib/jvm/java-17-openjdk-amd64/bin/java ] || ! command -v unzip >/dev/null || ! command -v curl >/dev/null; then
  apt-get update
  apt-get install -y openjdk-17-jdk-headless unzip curl ca-certificates
fi
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export PATH="$JAVA_HOME/bin:$PATH"
export ANDROID_HOME=/opt/android-sdk
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export GRADLE_USER_HOME=/opt/gradle-user-home
mkdir -p "$ANDROID_HOME" "$GRADLE_USER_HOME"
if [ ! -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]; then
  rm -rf /tmp/android-cli /tmp/cmdtools.zip
  curl -fsSL -o /tmp/cmdtools.zip https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip
  unzip -q /tmp/cmdtools.zip -d /tmp/android-cli
  rm -rf "$ANDROID_HOME/cmdline-tools"
  mkdir -p "$ANDROID_HOME/cmdline-tools"
  mv /tmp/android-cli/cmdline-tools "$ANDROID_HOME/cmdline-tools/latest"
  rm -rf /tmp/android-cli /tmp/cmdtools.zip
fi
sdk="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
yes | "$sdk" --sdk_root="$ANDROID_HOME" --licenses >/dev/null || true
"$sdk" --sdk_root="$ANDROID_HOME" "platforms;android-34" "build-tools;34.0.0"
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/tsd-agent"
printf 'sdk.dir=%s\n' "$ANDROID_HOME" > local.properties
chmod +x ./gradlew
python3 - <<'PY'
from pathlib import Path
env = {}
for line in Path("/opt/tsd-portal/.env").read_text(encoding="utf-8").splitlines():
    if line.startswith("Portal__Signing") and "=" in line:
        key, value = line.split("=", 1)
        env[key] = value.strip()
store = Path("/opt/tsd-portal/data/secrets/portal.keystore")
if not store.is_file():
    raise SystemExit("нет ключа подписи портала")
needed = ("Portal__SigningStorePassword", "Portal__SigningKeyPassword", "Portal__SigningKeyAlias")
missing = [name for name in needed if not env.get(name)]
if missing:
    raise SystemExit("в настройках портала нет " + ", ".join(missing))
Path("keystore.properties").write_text(
    "storeFile=" + str(store) + "\n"
    "storePassword=" + env["Portal__SigningStorePassword"] + "\n"
    "keyAlias=" + env["Portal__SigningKeyAlias"] + "\n"
    "keyPassword=" + env["Portal__SigningKeyPassword"] + "\n",
    encoding="utf-8",
)
PY
cleanup() { rm -f keystore.properties; }
trap cleanup EXIT
./gradlew assembleRelease --no-daemon
test -f app/build/outputs/apk/release/app-release.apk
echo "agent apk ready"
