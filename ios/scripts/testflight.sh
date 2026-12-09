#!/bin/sh
# 归档并导出/上传 iOS TestFlight 版本。
# 用法：
#   sh ios/scripts/testflight.sh --archive-only   # 仅验证 Release 归档（不上传）
#   sh ios/scripts/testflight.sh --upload         # 归档并直接上传到 App Store Connect (TestFlight)
# 可选环境变量：MARKETING_VERSION（默认读取 project.yml）、BUILD_NUMBER（默认 YYYYMMDDHHMM）。
set -eu

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

MODE="${1:---archive-only}"
case "$MODE" in
    --archive-only|--upload) ;;
    *)
        echo "用法: sh ios/scripts/testflight.sh [--archive-only | --upload]" >&2
        exit 2
        ;;
esac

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

BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"

mkdir -p ios/build
cp dict.bin ios/build/dict.bin
cp english.bin ios/build/english.bin

cd ios
swift run -c release --package-path ../swift icon \
    -ios-out WenshanHost/Assets.xcassets/AppIcon.appiconset/AppIcon.png
xcodegen generate

ARCHIVE_PATH="$ROOT/ios/build/Wenshan.xcarchive"
EXPORT_DIR="$ROOT/ios/build/TestFlightExport"
EXPORT_OPTIONS="$ROOT/ios/build/ExportOptions.plist"
rm -rf "$ARCHIVE_PATH" "$EXPORT_DIR"

VERSION_ARGS="CURRENT_PROJECT_VERSION=$BUILD_NUMBER"
if [ -n "${MARKETING_VERSION:-}" ]; then
    VERSION_ARGS="$VERSION_ARGS MARKETING_VERSION=$MARKETING_VERSION"
fi

# 归档阶段使用 Xcode 已登录账号自动管理 Provisioning Profile 与 CloudKit 权限。
# shellcheck disable=SC2086
xcodebuild \
    -project Wenshan.xcodeproj \
    -scheme WenshanHost \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE_PATH" \
    -allowProvisioningUpdates \
    $VERSION_ARGS \
    archive

echo "已生成归档: $ARCHIVE_PATH (Build $BUILD_NUMBER)"

if [ "$MODE" = "--archive-only" ]; then
    exit 0
fi

cat > "$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>upload</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${DEVELOPMENT_TEAM}</string>
	<key>uploadSymbols</key>
	<true/>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
</dict>
</plist>
PLIST

if [ "${USE_ASC_API_KEY:-0}" = "1" ]; then
    . "$ROOT/scripts/asc-auth.sh"
    trap asc_cleanup_auth EXIT INT TERM
    asc_prepare_xcodebuild_auth
    xcodebuild \
        -exportArchive \
        -archivePath "$ARCHIVE_PATH" \
        -exportOptionsPlist "$EXPORT_OPTIONS" \
        -exportPath "$EXPORT_DIR" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$ASC_KEY_PATH" \
        -authenticationKeyID "$ASC_KEY_ID" \
        -authenticationKeyIssuerID "$ASC_ISSUER_ID"
else
    xcodebuild \
        -exportArchive \
        -archivePath "$ARCHIVE_PATH" \
        -exportOptionsPlist "$EXPORT_OPTIONS" \
        -exportPath "$EXPORT_DIR" \
        -allowProvisioningUpdates
fi

echo "已上传到 App Store Connect (TestFlight), Build $BUILD_NUMBER"

# 上传后自动等待处理完成并分发到指定内测组（设置 SKIP_DISTRIBUTE=1 可跳过）。
if [ "${SKIP_DISTRIBUTE:-0}" != "1" ]; then
    set -- --bundle-id "$IOS_BUNDLE_ID" --build-number "$BUILD_NUMBER"
    if [ -n "${TESTFLIGHT_GROUP:-}" ]; then
        set -- "$@" --group "$TESTFLIGHT_GROUP"
    fi
    if [ -n "${TESTFLIGHT_NOTES:-}" ]; then
        set -- "$@" --whats-new "$TESTFLIGHT_NOTES"
    fi
    swift "$ROOT/scripts/asc-testflight-distribute.swift" "$@"
fi
