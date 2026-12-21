#!/bin/bash
# 在安装了 Xcode 的 Mac 上运行：生成未签名（unsigned）IPA
# 用法：  cd VideoVault && chmod +x build_unsigned_ipa.sh && ./build_unsigned_ipa.sh
set -euo pipefail

PROJECT="VideoVault.xcodeproj"
SCHEME="VideoVault"
CONFIG="Release"
OUT="$(cd "$(dirname "${1:-./output}")" 2>/dev/null && pwd)/$(basename "${1:-./output}")"
ARCHIVE="$OUT/VideoVault.xcarchive"
IPA="$OUT/VideoVault-unsigned.ipa"

echo "==> 清理旧产物"
rm -rf "$OUT"
mkdir -p "$OUT"

echo "==> 归档（无签名）"
xcodebuild archive \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -destination "generic/platform=iOS" \
  -archivePath "$ARCHIVE" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  SKIP_INSTALL=NO

echo "==> 打包 IPA"
APP="$ARCHIVE/Products/Applications/VideoVault.app"
if [ ! -d "$APP" ]; then
  echo "找不到 $APP" >&2
  exit 1
fi

# 移除可能存在的签名（确保是真正的 unsigned）
rm -rf "$APP/_CodeSignature" "$APP/embedded.mobileprovision"

STAGE="$OUT/Payload"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/VideoVault.app"
( cd "$OUT" && zip -qry "$IPA" Payload )

echo "==> 完成"
echo "IPA: $(cd "$OUT" && pwd)/VideoVault-unsigned.ipa"
ls -lh "$IPA"
