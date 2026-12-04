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
