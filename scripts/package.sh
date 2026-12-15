#!/bin/sh
# 生成可分发给家人的安装包：Developer ID 签名 → 苹果公证 → DMG。
# 公证凭据以 MiHomeMac 为名存在钥匙串。换电脑时用 App Store Connect API Key 重新保存：
#   xcrun notarytool store-credentials MiHomeMac --key <AuthKey_XXXX.p8 路径> --key-id <Key ID> --issuer <Issuer ID>
# 应用内更新（Sparkle）用 EdDSA 私钥给 DMG 签名，私钥也存在钥匙串，公钥写在 Config/App-Info.plist。
# 工具在构建后的 build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/ 中：
#   换电脑前用 generate_keys -x <文件> 导出私钥，新电脑上用 generate_keys -f <文件> 导入。私钥丢失后，已安装的版本将无法再自动更新。
# 发布时把生成的 MiHomeMac-<版本>.dmg 和 appcast.xml 一起上传到 GitHub Release；可选的 RELEASE_NOTES=<HTML 文件> 会作为更新窗口里的说明。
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

# 应用内更新：重命名为 Release 附件的文件名，签名并生成 appcast.xml。
INFO="$APP/Contents/Info.plist"
VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INFO")
DMG="$OUT/MiHomeMac-$VER.dmg"
mv "$OUT/MiHomeMac.dmg" "$DMG"
SPARKLE_BIN="$OUT/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin"
SIGNATURE=$("$SPARKLE_BIN/sign_update" "$DMG")
NOTES=""
if [ -n "${RELEASE_NOTES:-}" ]; then NOTES="<description><![CDATA[$(cat "$RELEASE_NOTES")]]></description>"; fi
cat > "$OUT/appcast.xml" <<X
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel>
<title>米家 for Mac</title>
<item>
<title>$VER</title>
<pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
<sparkle:version>$BUILD</sparkle:version>
<sparkle:shortVersionString>$VER</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
<sparkle:fullReleaseNotesLink>https://github.com/Honye/MiHome/releases/tag/v$VER</sparkle:fullReleaseNotesLink>
$NOTES
<enclosure url="https://github.com/Honye/MiHome/releases/download/v$VER/MiHomeMac-$VER.dmg" type="application/octet-stream" $SIGNATURE/>
</item>
</channel>
</rss>
X
echo "完成：${DMG}、${OUT}/appcast.xml（两者都要上传到 GitHub Release v${VER}）"
