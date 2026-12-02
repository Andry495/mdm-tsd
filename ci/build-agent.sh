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
if [ -n "${AGENT_KEYSTORE_B64:-}" ]; then
  echo "$AGENT_KEYSTORE_B64" | base64 -d > agent-release.keystore
  cat > keystore.properties <<EOF
storeFile=agent-release.keystore
storePassword=${AGENT_KEYSTORE_PASSWORD:?}
keyAlias=${AGENT_KEY_ALIAS:-tsd-agent}
keyPassword=${AGENT_KEY_PASSWORD:?}
EOF
  echo "release keystore from CI"
else
  echo "AGENT_KEYSTORE_B64 not set — release APK will use debug signature (Play Protect risk on PM)"
fi
chmod +x ./gradlew
./gradlew assembleRelease --no-daemon
test -f app/build/outputs/apk/release/app-release.apk
echo "agent apk ready"
