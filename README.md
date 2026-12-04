# 听书插件（AudioBookPlugin）for Gnoix

把 [whykang/ssts--Android](https://github.com/whykang/ssts--Android) 的**听书源插件体系**移植为 Gnoix 的原生插件 `.gnoixplugin`（API v1）。

> ✅ **编译状态（2026-12-04）**：GitHub Actions 云端编译已成功，产出 `AudioBookPlugin.gnoixplugin`（2.3MB，arm64 真机动态库）。已验证 Mach-O 类型、`apiVersion=1`、`entryClass`、`binaryPath` 与 framework 结构。可直接导入 Gnoix。仓库：`https://github.com/jxwangli/gnoix-audiobook-plugin`（已设为 Public 以使用 macOS runner）。

---

## ⚠️ 先看这里：为什么直接导入源码会报错

如果你把 `AudioBookPlugin.zip`（源码工程）导入 Gnoix，会看到：

> **导入失败：无效的插件包 — 插件包内缺少可加载的 `.framework` 或 `.dylib`**

这不是代码问题，而是：Gnoix 的插件**必须是编译好的 Mach-O 二进制**，源码不能直接导入。Gnoix 的导入校验（`ModulePluginLoader.installPlugin`）要求包内有 `manifest.json` + 一个可 `dlopen` 的 `.framework`/`.dylib`。

**Swift 源码必须在 macOS + Xcode 上编译成动态库，才能真正导入。** 本仓库已配置好 GitHub Actions，**你只需把代码推到自己的 GitHub 仓库，云端会自动编译并产出可导入的插件包**——不需要你有 Mac。

---

## 1. 快速开始：用 GitHub Actions 自动编译（推荐）

### 步骤

1. **把本工程推到你自己的 GitHub 仓库**
   ```bash
   cd AudioBookPlugin
   git init
   git add .
   git commit -m "init audiobook plugin"
   git remote add origin https://github.com/<你的用户名>/<你的仓库名>.git
   git branch -M main
   git push -u origin main
   ```
   > `git` 未配置身份时先执行：
   > `git config user.email "you@example.com"` 和 `git config user.name "YourName"`

2. **等待自动编译**
   - 打开你的仓库 → **Actions** 标签页 → 会看到名为「编译听书插件 .gnoixplugin」的 workflow 正在运行；
   - 首次运行约需 10–20 分钟（要 clone Gnoix 主工程 + CocoaPods + 两次编译）。

3. **下载插件包**
   - 编译成功后，在该次运行页面下方的 **Artifacts** 里下载 `AudioBookPlugin.gnoixplugin`（是个 zip）；
   - 解压得到 `AudioBookPlugin.gnoixplugin` 文件。

4. **导入 Gnoix**
   - Gnoix → 设置 → 插件管理 → 导入插件 → 选择 `AudioBookPlugin.gnoixplugin`；
   - **重启 Gnoix** 后生效。

### 编译失败怎么办

GitHub Actions 会保留完整日志。若失败：
- 进入 Actions → 点开失败的那次运行 → 展开红色的步骤 → 把**报错信息**（`error:` 行）复制给我；
- 这是正常的迭代过程：源码首次在真实 Xcode 编译，可能需要按编译器反馈修几处细节。

也可在 Actions 页面点 **Run workflow** 手动重新触发。

---

## 2. 它做了什么

Gnoix 与 ssts 的"插件"是两套东西：

| | ssts 插件 | Gnoix 插件 |
|---|---|---|
| 形态 | ZIP（manifest.json + JS 脚本） | Swift 编译的动态库 `.gnoixplugin` |
| 接口 | `registerSource({...})` + `this.host.*` | `GnoixPluginEntryPoint` / `GnoixModule` 协议 |
| 解析 | 类 jsoup 的 `select/first/absUrl` | SwiftSoup |

本插件在 Gnoix 内**重建了 ssts 的宿主环境**，让现有 ssts 源脚本几乎零修改即可运行：

- 内置 **JavaScriptCore** 引擎，注入 `registerSource` / `str` / `int` / `items` / `at` / `regexInt` / `parseJson` / `md5` / `sha256` / `base64` 等全局函数；
- 实现 `this.host.*` 全部能力（`getString` / `getHtml` / `getJson` / `fetch` / `status` / `parseHtml` / `render` / `sniff` / `cookies` / `getPref` / `setPref` / `toast` / `log` / `progress` / `sleep` / `readCache` / `writeCache` / `cacheAge` / `userAgent` 等）；
- 用 SwiftSoup 实现 `select / first / text / attr / absUrl / html / tag / children / parent` 等 DOM API（"空元素"链式调用不崩）；
- 提供**书架 / 发现（分类 + 聚合搜索）/ 播放 / 插件管理**四个页面，对齐 ssts 交互；
- 播放器支持后台播放、断点续播、倍速、音量、定时关闭、快进快退。

---

## 3. 目录结构

```
AudioBookPlugin/
├── manifest.json                      # Gnoix 插件清单（apiVersion=1, entryClass 等）
├── .github/workflows/build-plugin.yml # ★ GitHub Actions 自动编译流水线
├── ci/
│   ├── project.yml                    # ★ xcodegen 工程描述（链接真实 GnoixPluginKit）
│   ├── pack.sh                        # ★ 组装 .gnoixplugin 包
│   └── frameworks/                    # 编译期生成的 GnoixPluginKit.framework（CI 产物）
├── Package.swift                      # 独立语法检查用（非官方构建路径）
├── PluginSupport/
│   └── AudioBookPlugin-Info.plist     # 插件 Info.plist（GnoixPluginID / EntryClass / APIVersion）
├── PluginKitShim/                     # Gnoix 官方 MIT 契约副本，仅供独立语法检查
├── Sources/
│   ├── Entry/                         # 入口 register() + 模块注册器 + 路由代理
│   ├── Module/                        # GnoixModule 实现 + 环境/弹层提供者
│   ├── Core/                          # ★ 移植核心：JS 引擎、宿主 API 兼容层、DOM、ZIP 加载、源注册表
│   │   ├── SstsJSEngine.swift
│   │   ├── SSTSHostBridge.swift
│   │   ├── SSTSDOMElement.swift
│   │   ├── WebViewSniffer.swift
│   │   ├── PluginLoader.swift
│   │   ├── SourceRegistry.swift
│   │   └── Models.swift
│   ├── Player/                        # 播放器 + 书架
│   └── UI/                            # 书架/发现/播放/插件/设置页
├── Examples/demo.zip                  # 可导入的示例听书源（验证整条链路）
└── README.md
```

---

## 4. 关键技术说明：为什么必须链接真实 GnoixPluginKit

这是整个移植里最容易踩坑、也最容易被误解的一点：

- Gnoix 的 `ModuleRegistry.shared`、`ModuleSettingsRegistry.shared` 等都是 **Swift 静态单例**；
- 插件通过 `import GnoixPluginKit` 调用 `ModuleRegistry.shared.register(...)` 注册自己的模块；
- 如果插件把契约源码**编进自己的二进制**，就会得到"第二份" `ModuleRegistry`，模块注册进去后宿主读的是自己那份——**模块永远不显示**；
- 正确做法是**动态链接**宿主已加载的 `GnoixPluginKit.framework`。dyld 按 `LC_ID_DYLIB`（`@rpath/GnoixPluginKit.framework/GnoixPluginKit`）复用同一镜像，单例和协议一致性都统一。这也是官方 RelocPlugin 在 Gnoix 主工程内一起编译的原因。

本仓库的 `ci/project.yml` 已按此配置：`framework: frameworks/GnoixPluginKit.framework` 且 `embed: false`。

---

## 5. 安装听书源

插件装好后，进入 Gnoix 的听书插件 → 设置 → 源管理，导入 ssts 格式的 ZIP 源（可直接用 `Examples/demo.zip` 验证）。来源脚本遵循 ssts 插件开发文档的 `registerSource` + `this.host.*` 约定。

---

## 6. 已知限制与实测提醒

1. **首次编译需迭代**：源码此前未在真实 Xcode 编译过，Actions 首次可能报 Swift 编译错误，把日志发我逐项修。
2. **`render` / `sniff`（WebView 嗅探）**：依赖 WKWebView + JS 请求 hook，调用 `audio()` 必须经 `Task.detached`（UI 层已如此，否则死锁）；WKWebView 默认移动 UA，`desktop: true` 的站点可能需要扩展。
3. **签名**：Gnoix 导入时会用当前证书自动递归重签，通常无需本地签名；如需本地签，在 Actions 里设置 `SIGN_IDENTITY` secret。
4. **合规**：Gnoix 宿主 AGPL-3.0、PluginKit SDK MIT；ssts 源脚本授权条款其文档未写明，公开分发前请确认。**示例源仅用于教学，勿内置任何有版权的内容**。

---

## 7. API 对照表

| ssts 宿主 API | 本插件实现 | 状态 |
|---|---|---|
| `registerSource` / 全局辅助函数 | `SstsJSEngine`（JavaScriptCore 注入） | ✅ |
| `getString` / `getHtml` / `getJson` / `fetch` | `SSTSHostBridge`（URLSession） | ✅ |
| `status`（仅取状态码） | `SSTSHostBridge` | ✅ |
| `parseHtml` / DOM 操作 | `SSTSDOMElement`（SwiftSoup） | ✅ |
| `cookies`（登录共享 Cookie） | `SSTSHostBridge`（共享 HTTPCookieStorage） | ✅ |
| `getPref` / `setPref` / `readCache` / `writeCache` / `cacheAge` | `SSTSHostBridge` + Gnoix 偏好/缓存能力 | ✅ |
| `toast` / `log` / `progress` / `sleep` / `userAgent` | `SSTSHostBridge` | ✅ |
| `render` / `sniff`（WebView 脚本/嗅探） | `WebViewSniffer`（WKWebView + 请求 hook） | ✅ |
| `getStrings`（并发请求） | `SSTSHostBridge` | ✅ |
| `aesEcbDecrypt` | `SSTSHostBridge`（CommonCrypto） | ✅ |

<!-- CI 触发: 2026-12-04T11:40:24Z -->
