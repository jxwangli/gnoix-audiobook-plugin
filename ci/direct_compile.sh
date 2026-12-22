#!/bin/bash
# 直编兜底：绕过 xcodebuild 的 XCBBuildService（Xcode 26.6 在 SwiftDriver 启动瞬间崩溃），
# 直接调用成功构建时记录的同款 swiftc + clang 命令，复用 xcodebuild 在崩溃前已生成的
# 辅助文件（SwiftFileList / OutputFileMap / hmap / VFS overlay / LinkFileList 等）。
# 用法：bash ci/direct_compile.sh "<workspace 绝对路径>"
set -euo pipefail

WS="${1:-$PWD}"
CI_DIR="$WS/AudioBookPlugin/ci"
XCODE=$(xcode-select -p | sed 's#/Contents/Developer##')
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
SWIFTC_BIN=$(xcrun --find swiftc)
CLANG_BIN=$(xcrun --find clang)

echo "直编兜底：WS=$WS XCODE=$XCODE SDK=$SDK"

render() {
  sed -e "s#@@WS@@#$WS#g" \
      -e "s#/Applications/Xcode_26.6.app#$XCODE#g" \
      -e "s#$XCODE/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS26.5.sdk#$SDK#g" \
      "$1"
}

# 1) 预置链接响应文件（崩溃前可能尚未生成；空文件即可，主链接参数已在 clang 命令中显式给出）
INT="$WS/PluginDerivedData/Build/Intermediates.noindex"
for t in AudioBookPlugin SwiftSoup ZIPFoundation; do
  resp=$(find "$INT/$t.build" -name "${t}-linker-args.resp" 2>/dev/null | head -1)
  if [ -z "$resp" ]; then
    objdir=$(find "$INT/$t.build" -type d -name 'arm64' 2>/dev/null | head -1)
    if [ -n "$objdir" ]; then
      : > "$objdir/${t}-linker-args.resp"
      echo "  预置空响应文件：$objdir/${t}-linker-args.resp"
    fi
  fi
done

# 2) 直接 swiftc 编译（跳过 XCBBuildService / SwiftDriver 调度）
SWIFTC_CMD=$(render "$CI_DIR/cmd_swiftc.tpl")
# 用实际工具链绝对路径替换模板中的 swiftc 路径
SWIFTC_CMD=${SWIFTC_CMD/"$XCODE/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"/"$SWIFTC_BIN"}
echo "===== 直编 swiftc ====="
bash -c "$SWIFTC_CMD"

# 3) 直接 clang 链接成 AudioBookPlugin.framework/AudioBookPlugin
LD_CMD=$(render "$CI_DIR/cmd_ld.tpl")
LD_CMD=${LD_CMD/"$XCODE/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"/"$CLANG_BIN"}
echo "===== 直编 clang 链接 ====="
bash -c "$LD_CMD"

FWDIR="$WS/PluginDerivedData/Build/Products/Release-iphoneos/AudioBookPlugin.framework"
FW="$FWDIR/AudioBookPlugin"
if [ ! -f "$FW" ]; then
  echo "❌ 直编未产出 framework 二进制：$FW"
  exit 1
fi

# 4) 补生成 Info.plist（xcodebuild 在崩溃前尚未执行 CopyPlistFile）
python3 - "$WS/AudioBookPlugin/PluginSupport/AudioBookPlugin-Info.plist" \
          "$WS/AudioBookPlugin/manifest.json" "$FWDIR/Info.plist" <<'PY'
import sys, json
tpl, manifest, out = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(tpl, encoding='utf-8').read()
ver = json.load(open(manifest, encoding='utf-8'))['version']
for k, v in {
    '$(DEVELOPMENT_LANGUAGE)': 'zh_CN',
    '$(EXECUTABLE_NAME)': 'AudioBookPlugin',
    '$(PRODUCT_BUNDLE_IDENTIFIER)': 'cn.oily.gnoix.plugin.audiobook',
    '$(PRODUCT_NAME)': 'AudioBookPlugin',
    '$(PRODUCT_BUNDLE_PACKAGE_TYPE)': 'FMWK',
    '$(MARKETING_VERSION)': ver,
    '$(CURRENT_PROJECT_VERSION)': '1',
}.items():
    s = s.replace(k, v)
open(out, 'w', encoding='utf-8').write(s)
print('  ✅ Info.plist 已生成：', out)
PY

echo "✅ 直编成功：$FW ($(stat -c%s "$FW" 2>/dev/null || stat -f%z "$FW") 字节)"
