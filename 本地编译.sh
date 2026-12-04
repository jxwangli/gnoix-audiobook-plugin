#!/usr/bin/env bash
# ============================================================
# 听书插件 本地一键编译脚本（在 Mac + Xcode 环境下运行）
# 产出：AudioBookPlugin.gnoixplugin（可直接导入 Gnoix）
#
# 用法：
#   1. 确保已安装 Xcode（sudo xcode-select -s /Applications/Xcode.app）
#   2. 确保已安装 Homebrew、xcodegen、CocoaPods：
#        brew install xcodegen
#        sudo gem install cocoapods --no-document
#   3. 在「源码包解压目录」的父目录运行本脚本，例如：
#        cd /path/to/工作目录
#        bash 本地编译.sh
#   脚本会自动 clone Gnoix 宿主源码、编译依赖、编译插件、打包。
# ============================================================
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

echo "==> [1/6] 选择 Xcode"
sudo xcode-select -s /Applications/Xcode.app
xcodebuild -version

echo "==> [2/6] 检查/安装编译工具"
command -v xcodegen >/dev/null || { echo "缺少 xcodegen，请先 brew install xcodegen"; exit 1; }
command -v pod >/dev/null || { echo "缺少 CocoaPods，请先 sudo gem install cocoapods"; exit 1; }

echo "==> [3/6] 克隆 Gnoix 宿主源码（提供 GnoixPluginKit 契约）"
if [ ! -d Gnoix ]; then
  git clone --depth 1 https://github.com/oilycn/Gnoix.git Gnoix
fi
echo "Gnoix 版本：$(git -C Gnoix rev-parse --short HEAD)"

echo "==> [4/6] 安装 Gnoix 依赖（pod install）"
cd Gnoix
pod install || pod install --repo-update
cd "$ROOT"

echo "==> [5/6] 编译 GnoixPluginKit.framework 与 Kingfisher.framework"
mkdir -p ci/frameworks
xcodebuild \
  -workspace Gnoix/Gnoix.xcworkspace \
  -scheme GnoixPluginKit \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath ./DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
  build

FW=$(find ./DerivedData/Build/Products -type d -name 'GnoixPluginKit.framework' | head -1)
[ -n "$FW" ] || { echo "❌ 未找到 GnoixPluginKit.framework"; exit 1; }
find "$FW" -name 'GnoixPluginKit.swiftmodule' | grep -q . || { echo "❌ framework 缺少 swiftmodule"; exit 1; }
cp -R "$FW" ci/frameworks/
echo "✅ GnoixPluginKit.framework 已就绪"

KF=$(find ./DerivedData/Build/Products -type d -name 'Kingfisher.framework' | head -1)
[ -n "$KF" ] || { echo "❌ 未找到 Kingfisher.framework"; exit 1; }
cp -R "$KF" ci/frameworks/
echo "✅ Kingfisher.framework 已就绪"

echo "==> [6/6] 生成工程 + 编译插件 + 打包"
cd ci
xcodegen generate --spec project.yml
xcodebuild \
  -project AudioBookPlugin.xcodeproj \
  -scheme AudioBookPlugin \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath ../PluginDerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
  clean build
cd "$ROOT"

PLUGIN_FW=$(find ./PluginDerivedData/Build/Products -type d -name 'AudioBookPlugin.framework' | head -1)
[ -n "$PLUGIN_FW" ] || { echo "❌ 未找到 AudioBookPlugin.framework"; exit 1; }
echo "✅ AudioBookPlugin.framework 已就绪：$PLUGIN_FW"

bash ci/pack.sh "$PLUGIN_FW" ci/out

echo ""
echo "🎉 完成！插件包：$(cd ci/out && pwd)/AudioBookPlugin.gnoixplugin"
echo "   导入：Gnoix → 设置 → 插件管理 → 导入插件 → 选该文件 → 重启 Gnoix"
