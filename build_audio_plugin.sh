#!/usr/bin/env bash
# 构建 AudioBookPlugin.gnoixplugin
# 对齐 Gnoix 官方约定：把本目录放到 Gnoix 主工程的 AudioBookPlugin/ 下，
# 并把 PluginSupport/AudioBookPlugin-Info.plist 放到 PluginSupport/，
# 然后在 Gnoix 根目录执行：./scripts/build_plugins.sh AudioBookPlugin
#
# 本脚本是“独立工程”模式的便捷封装：用 xcodebuild 编译动态库并手动打包。
# 需在 macOS + Xcode 16+ 上运行。

set -euo pipefail

PLUGIN_NAME="AudioBookPlugin"
ROOT="$(cd "$(dirname "$0")" && pwd)"
DIST="${ROOT}/dist"
BUILD_DIR="${ROOT}/.build"
FRAMEWORK="${BUILD_DIR}/Build/Products/Release-iphoneos/${PLUGIN_NAME}.framework"

echo "==> [1/5] 检查环境"
[[ "$(uname)" == "Darwin" ]] || { echo "错误：本脚本必须在 macOS 上运行"; exit 1; }
command -v xcodebuild >/dev/null || { echo "错误：未找到 xcodebuild，请安装 Xcode 16+"; exit 1; }

echo "==> [2/5] 清理旧产物"
rm -rf "${DIST}" "${BUILD_DIR}"
mkdir -p "${DIST}" "${BUILD_DIR}"

echo "==> [3/5] 编译动态库（真机 arm64，Library Evolution 保证 ABI 稳定）"
xcodebuild \
  -project "${ROOT}/${PLUGIN_NAME}.xcodeproj" \
  -scheme "${PLUGIN_NAME}" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "${BUILD_DIR}" \
  BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
  only_active_arch=NO \
  CODE_SIGNING_ALLOWED=NO \
  build

[[ -d "${FRAMEWORK}" ]] || { echo "错误：未找到编译产物 ${FRAMEWORK}"; exit 1; }

echo "==> [4/5] 组装 .gnoixplugin 包"
PLUGIN_DIR="${DIST}/${PLUGIN_NAME}.gnoixplugin"
mkdir -p "${PLUGIN_DIR}/${PLUGIN_NAME}.framework"
cp -R "${FRAMEWORK}/." "${PLUGIN_DIR}/${PLUGIN_NAME}.framework/"
cp "${ROOT}/manifest.json" "${PLUGIN_DIR}/manifest.json"
cp "${ROOT}/PluginSupport/${PLUGIN_NAME}-Info.plist" "${PLUGIN_DIR}/${PLUGIN_NAME}.framework/Info.plist"

echo "==> [5/5] 自签（用你的证书对动态库及依赖重签）"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  find "${PLUGIN_DIR}" -type f \( -name '*.framework' -o -perm -u+x \) -print0 2>/dev/null || true
  codesign --force --sign "${SIGN_IDENTITY}" --timestamp=none \
    "${PLUGIN_DIR}/${PLUGIN_NAME}.framework" || echo "警告：自签失败，可稍后在 Gnoix 内由宿主重签"
else
  echo "提示：未设置 SIGN_IDENTITY，跳过本地签名。"
  echo "      Gnoix 插件管理器导入时会用当前证书自动递归重签，可不签。"
fi

echo "完成：${PLUGIN_DIR}"
echo "导入方式：Gnoix → 设置 → 插件管理 → 从文件导入插件，选择上面的 .gnoixplugin，然后重启 Gnoix。"
