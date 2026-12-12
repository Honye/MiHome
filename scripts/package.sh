#!/bin/sh
# 生成可分发给家人的安装包：Developer ID 签名 → 苹果公证 → DMG。
# 公证凭据以 MiHomeMac 为名存在钥匙串。换电脑时用 App Store Connect API Key 重新保存：
#   xcrun notarytool store-credentials MiHomeMac --key <AuthKey_XXXX.p8 路径> --key-id <Key ID> --issuer <Issuer ID>
set -eu
cd "$(dirname "$0")/.."
PROFILE=${NOTARY_PROFILE:-MiHomeMac}
OUT=build
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# 构建过程会让系统登记多份同名应用，与已安装的版本冲突，使小组件无法刷新；结束时一并清理。
cleanup() {
  find "$PWD/$OUT" -name MiHomeMac.app -type d -prune 2>/dev/null | while read -r app; do "$LSREGISTER" -u "$app" 2>/dev/null || true; done
  rm -rf "$OUT/DerivedData" "$OUT/dmg"
}
trap cleanup EXIT

rm -rf "$OUT"; mkdir -p "$OUT/dmg"

xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || {
  echo "没有找到公证凭据“$PROFILE”，请先按脚本开头的说明保存。" >&2; exit 1; }

cat > "$OUT/export.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>teamID</key><string>JUWHF23XW6</string>
<key>signingStyle</key><string>automatic</string>
</dict></plist>
P
# 版本号必须每次不同，否则系统不会重新识别控件和小组件。
# -allowProvisioningUpdates 会在开发者账号中生成 Developer ID 描述文件。
xcodebuild -project MiHomeMac.xcodeproj -scheme MiHomeMac -configuration Release -derivedDataPath "$OUT/DerivedData" \
  -destination 'generic/platform=macOS' -archivePath "$OUT/MiHomeMac.xcarchive" -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$(date +%Y%m%d%H%M%S)" archive -quiet
xcodebuild -exportArchive -archivePath "$OUT/MiHomeMac.xcarchive" -exportPath "$OUT/export" \
  -exportOptionsPlist "$OUT/export.plist" -allowProvisioningUpdates -quiet

APP="$OUT/export/MiHomeMac.app"
codesign --verify --deep --strict "$APP"
ditto "$APP" "$OUT/dmg/MiHomeMac.app"
ln -s /Applications "$OUT/dmg/Applications"
hdiutil create -volname "米家" -srcfolder "$OUT/dmg" -format UDZO -ov "$OUT/MiHomeMac.dmg" -quiet
codesign --sign "Developer ID Application" --timestamp "$OUT/MiHomeMac.dmg"
xcrun notarytool submit "$OUT/MiHomeMac.dmg" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$OUT/MiHomeMac.dmg"
spctl --assess --type open --context context:primary-signature --verbose "$OUT/MiHomeMac.dmg"
echo "完成：$OUT/MiHomeMac.dmg"
