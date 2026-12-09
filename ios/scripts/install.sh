#!/bin/sh
# 构建真机版并安装到已连接的 iPhone/iPad。
# 可选环境变量：DEVICE_UDID（默认自动取第一台已连接的真机）、CONFIGURATION（默认 Release）。
set -eu

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

. "$ROOT/scripts/load-signing-env.sh"
load_wenshan_signing_env "$ROOT"
if [ -z "${DEVELOPMENT_TEAM:-}" ]; then
    echo "缺少 DEVELOPMENT_TEAM：请复制 signing.example.env 为 signing.local.env 并填入你的 Apple Developer Team ID" >&2
    exit 1
fi
write_wenshan_signing_xcconfig "$ROOT"

if [ ! -f dict.bin ] || [ ! -f english.bin ]; then
    echo "缺少 dict.bin 或 english.bin，先运行 sh swift/scripts/build.sh 生成词表" >&2
    exit 1
fi

DEVICE_UDID="${DEVICE_UDID:-$(xcrun devicectl list devices --columns identifier,state 2>/dev/null | awk '/available|connected/ {print $1; exit}')}"
if [ -z "$DEVICE_UDID" ]; then
    echo "未找到已连接的 iOS 设备，请连接真机或通过 DEVICE_UDID=... 指定" >&2
    exit 1
fi

CONFIGURATION="${CONFIGURATION:-Release}"

mkdir -p ios/build
cp dict.bin ios/build/dict.bin
cp english.bin ios/build/english.bin

cd ios
swift run -c release --package-path ../swift icon \
    -ios-out WenshanHost/Assets.xcassets/AppIcon.appiconset/AppIcon.png
xcodegen generate

xcodebuild \
    -project Wenshan.xcodeproj \
    -scheme WenshanHost \
    -configuration "$CONFIGURATION" \
    -sdk iphoneos \
    -destination "id=$DEVICE_UDID" \
    -derivedDataPath build/DerivedDataDevice \
    -allowProvisioningUpdates \
    build

APP_PATH="build/DerivedDataDevice/Build/Products/${CONFIGURATION}-iphoneos/WenshanHost.app"
xcrun devicectl device install app --device "$DEVICE_UDID" "$APP_PATH"
echo "已安装到真机 $DEVICE_UDID: $APP_PATH"
