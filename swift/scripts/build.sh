#!/bin/sh
# 编译 Wenshan.app：词表 + 图标 + Xcode 自动签名（含 CloudKit 权限）或 ADHOC=1 退回 SwiftPM 打包。
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

if [ ! -f dict.bin ]; then
	echo "缺少 dict.bin，先生成词表" >&2
	sh scripts/fetch-dict.sh
	swift run -c release --package-path swift dictgen -o dict.bin \
		-min-long-weight 20 \
		-aux build/aux/moqi_aux_code.txt \
		build/wanxiang/zi.dict.yaml \
		build/wanxiang/duoyin.dict.yaml \
		build/wanxiang/jichu.dict.yaml \
		build/wanxiang/diming.dict.yaml \
		build/wanxiang/mingren.dict.yaml
fi
if [ ! -f english.bin ]; then
	echo "缺少 english.bin，先生成英文词表" >&2
	sh scripts/fetch-dict.sh
	swift run -c release --package-path swift dictgen -english -o english.bin \
		build/wanxiang/en.dict.yaml
fi

# 图标产物已经在就直接复用。
if [ ! -f build/Wenshan.iconset/icon_512x512@2x.png ] ||
	[ ! -f build/WenshanMenu.iconset/icon_22x16@2x.png ]; then
	swift run -c release --package-path swift icon \
		-out build/Wenshan.iconset -menu-out build/WenshanMenu.iconset
fi
mkdir -p build
iconutil -c icns build/Wenshan.iconset -o build/Wenshan.icns
# 输入源图标是 22×16 pt：系统按屏幕倍率取 1x/2x 帧。
sips -s format tiff -s dpiWidth 72 -s dpiHeight 72 \
	build/WenshanMenu.iconset/icon_22x16.png \
	--out build/.menu-1x.tiff >/dev/null
sips -s format tiff -s dpiWidth 144 -s dpiHeight 144 \
	build/WenshanMenu.iconset/icon_22x16@2x.png \
	--out build/.menu-2x.tiff >/dev/null
tiffutil -cat build/.menu-1x.tiff build/.menu-2x.tiff \
	-out build/WenshanMenu.tiff >/dev/null
rm -f build/.menu-1x.tiff build/.menu-2x.tiff

. "$ROOT/scripts/load-signing-env.sh"
load_wenshan_signing_env "$ROOT"

app=build/Wenshan.app

if [ "${ADHOC:-0}" != "1" ] && [ -n "${DEVELOPMENT_TEAM:-}" ] && command -v xcodegen >/dev/null 2>&1; then
	# 正式签名构建：使用本地 signing.local.env 中的 Team ID 与 Xcode 自动签名（含 CloudKit 权限）。
	write_wenshan_signing_xcconfig "$ROOT"
	mkdir -p macos/build/Resources
	cp dict.bin macos/build/Resources/dict.bin
	cp english.bin macos/build/Resources/english.bin
	cp build/Wenshan.icns macos/build/Resources/Wenshan.icns
	cp build/WenshanMenu.tiff macos/build/Resources/WenshanMenu.tiff

	ARCH=$(uname -m)
	(
		cd macos
		xcodegen generate
		xcodebuild \
			-project WenshanMac.xcodeproj \
			-scheme Wenshan \
			-configuration Release \
			-destination "platform=macOS,arch=$ARCH" \
			-derivedDataPath build/DerivedData \
			-allowProvisioningUpdates \
			build
	)

	rm -rf "$app"
	cp -R macos/build/DerivedData/Build/Products/Release/Wenshan.app "$app"
	echo "已生成（正式签名 + CloudKit: ${CLOUDKIT_CONTAINER_ID}）: $app"
	exit 0
fi

# 退回纯 SwiftPM + ad-hoc 构建（不包含 CloudKit provisioning profile）。
swift build -c release --package-path swift --product WenshanSwift

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp swift/.build/release/WenshanSwift "$app/Contents/MacOS/Wenshan"
cp swift/Resources/Info.plist "$app/Contents/Info.plist"
cp dict.bin "$app/Contents/Resources/dict.bin"
cp english.bin "$app/Contents/Resources/english.bin"
cp build/Wenshan.icns "$app/Contents/Resources/Wenshan.icns"
cp build/WenshanMenu.tiff "$app/Contents/Resources/WenshanMenu.tiff"
cp -R swift/Resources/zh-Hans.lproj swift/Resources/en.lproj "$app/Contents/Resources/"
printf 'APPL????' > "$app/Contents/PkgInfo"
codesign --force --sign "${CODESIGN_IDENTITY:--}" \
	--identifier im.wenshan.inputmethod.Wenshan "$app"
echo "已生成（ad-hoc）: $app"
