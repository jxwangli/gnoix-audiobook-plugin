#!/usr/bin/env bash
# 把编译好的 AudioBookPlugin.framework 组装成 Gnoix 可导入的 .gnoixplugin 包
# 用法: bash pack.sh <编译产物framework路径> <输出目录>
#
# Gnoix 导入校验（ModulePluginLoader.installPlugin）：
#   1. 包内必须有 manifest.json
#   2. manifest.apiVersion == 宿主 apiVersion (1)
#   3. locateBinary 必须找到 .framework 或 .dylib

set -euo pipefail

PLUGIN_FW="$1"
OUT_DIR="$2"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

[[ -d "$PLUGIN_FW" ]] || { echo "错误：framework 不存在：$PLUGIN_FW"; exit 1; }
mkdir -p "$OUT_DIR"

PKG="$OUT_DIR/AudioBookPlugin.gnoixplugin"
rm -rf "$PKG"
mkdir -p "$PKG"

# 1. 拷贝 framework（宿主校验 locateBinary 会遍历包内 *.framework）
cp -R "$PLUGIN_FW" "$PKG/AudioBookPlugin.framework"
echo "✅ 已放入 AudioBookPlugin.framework"

# 【v1.1.37】体积优化：剔除运行时用不到的编译元数据与调试符号。
# 宿主加载只依赖：Mach-O 二进制 + Info.plist + manifest.json；
# 入口类 GnoixAudioBookPlugin 由 ObjC runtime 注册（SWIFT_CLASS_NAMED），
# strip 本地符号不影响 NSClassFromString 查找。官方三插件均不带这些文件。
FW="$PKG/AudioBookPlugin.framework"
# 1a. 删除 swiftmodule / swiftinterface / Headers（跨模块分发才用，插件不对外暴露 API）
rm -rf "$FW/Modules" "$FW/Headers"
# 1b. 删除可能存在的 dSYM 调试符号包
find "$PKG" -maxdepth 2 -name '*.dSYM' -type d -exec rm -rf {} + 2>/dev/null || true
echo "✅ 已剔除 Modules/Headers/dSYM（编译元数据，运行时不需要）"

# 2. 确认 framework 可执行文件真实存在，并据此修正 manifest.binaryPath
EXE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' \
  "$PKG/AudioBookPlugin.framework/Info.plist" 2>/dev/null || echo "")
if [[ -z "$EXE" ]]; then
  # 回退：framework 目录内与 framework 同名的文件
  EXE="AudioBookPlugin"
fi
if [[ ! -f "$PKG/AudioBookPlugin.framework/$EXE" ]]; then
  echo "❌ framework 内找不到可执行文件：$EXE"
  ls -la "$PKG/AudioBookPlugin.framework"
  exit 1
fi
echo "✅ framework 可执行文件：$EXE"

# 2b.【v1.1.37】strip 本地调试符号（Swift 未 strip 时符号表可达 6MB+）。
# -x 仅移除本地（非外部）符号，保留动态库加载所需的外部符号与 ObjC 类元数据，
# 因此 NSClassFromString("GnoixAudioBookPlugin") 仍可找到入口，宿主加载不受影响。
BIN="$FW/$EXE"
if command -v strip >/dev/null 2>&1; then
  BEFORE=$(stat -f%z "$BIN" 2>/dev/null || stat -c%s "$BIN")
  strip -x "$BIN" 2>/dev/null && echo "✅ strip -x 完成：$((BEFORE/1024))KB → $(( $(stat -f%z "$BIN" 2>/dev/null || stat -c%s "$BIN")/1024 ))KB" \
    || echo "⚠️ strip 失败，保留原二进制（不影响功能）"
else
  echo "⚠️ 未找到 strip，跳过（不影响功能）"
fi

# 3. 生成 manifest.json（binaryPath 指向包内真实可执行文件，相对于包根目录）
python3 - "$ROOT/manifest.json" "$PKG/manifest.json" "$EXE" <<'PY'
import json, sys
src, dst, exe = sys.argv[1], sys.argv[2], sys.argv[3]
with open(src, encoding='utf-8') as f:
    m = json.load(f)
# apiVersion 必须与宿主一致（当前为 1）
m['apiVersion'] = 1
m['entryClass'] = 'GnoixAudioBookPlugin'
# binaryPath 相对包根目录，locateBinary 用它精确定位 Mach-O
m['binaryPath'] = f'AudioBookPlugin.framework/{exe}'
with open(dst, 'w', encoding='utf-8') as f:
    json.dump(m, f, ensure_ascii=False, indent=2)
print('✅ 已生成 manifest.json, binaryPath =', m['binaryPath'])
PY

# 4. 自签（可选）：若注入了签名凭据则对二进制签名；否则宿主导入时会自动重签
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  echo "==> 使用证书签名：$SIGN_IDENTITY"
  codesign --force --sign "$SIGN_IDENTITY" --timestamp=none \
    --options runtime "$PKG/AudioBookPlugin.framework"
  echo "✅ 已签名"
else
  echo "ℹ️ 未设置 SIGN_IDENTITY，跳过本地签名；Gnoix 导入时会自动递归重签。"
fi

echo ""
echo "🎉 插件包已生成：$PKG"
echo "   导入方式：Gnoix → 设置 → 插件管理 → 导入插件，选择该 .gnoixplugin，然后重启 Gnoix。"
ls -lh "$PKG"
