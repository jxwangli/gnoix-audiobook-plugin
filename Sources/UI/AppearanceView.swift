import SwiftUI

/// 【v1.5.0】外观设置：对齐 5.8.1 Theme（主题色 + 深浅模式）
struct AppearanceView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    private let themes: [(name: String, hex: String, color: Color)] = [
        ("默认", "", .orange),
        ("橘红", "#FF6B35", Color(red: 1.0, green: 0.42, blue: 0.21)),
        ("靛蓝", "#4A6CF7", Color(red: 0.29, green: 0.42, blue: 0.97)),
        ("青绿", "#11A683", Color(red: 0.07, green: 0.65, blue: 0.51)),
        ("玫红", "#E0457B", Color(red: 0.88, green: 0.27, blue: 0.48)),
        ("紫罗兰", "#8E5BD6", Color(red: 0.56, green: 0.36, blue: 0.84))
    ]

    var body: some View {
        Form {
            Section("主题色") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 60))], spacing: 14) {
                    ForEach(themes, id: \.name) { t in
                        Button {
                            settings.setAccent(t.hex)
                        } label: {
                            VStack(spacing: 6) {
                                ZStack {
                                    Circle().fill(t.color).frame(width: 40, height: 40)
                                    if settings.accentHex == t.hex {
                                        Image(systemName: "checkmark").foregroundColor(.white)
                                    }
                                }
                                Text(t.name).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("显示模式") {
                Picker("外观", selection: Binding(
                    get: { settings.colorScheme },
                    set: { settings.setColorScheme($0) }
                )) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                }
                .pickerStyle(.segmented)
            }

            // 【v1.1.7】播放页皮肤（对齐官方播放器皮肤切换）
            Section("播放页皮肤") {
                Picker("皮肤", selection: Binding(
                    get: { settings.playerSkin },
                    set: { settings.setPlayerSkin($0) }
                )) {
                    Text("封面光晕").tag(0)
                    Text("深空蓝").tag(1)
                    Text("暖阳棕").tag(2)
                    Text("墨绿").tag(3)
                }
                .pickerStyle(.segmented)
                Text("「封面光晕」随封面取色；其余为固定配色，切换后立即在播放页生效。")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
        .navigationTitle("外观")
    }
}

/// 【v1.5.0】关于 / 公告：对齐 5.8.1 Notices / Updater / LogPageScreen
struct AboutView: View {
    @EnvironmentObject private var registry: SourceRegistry
    var body: some View {
        Form {
            Section {
                HStack {
                    Image(systemName: "headphones.circle.fill").font(.system(size: 44)).foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("听书").font(.title3.bold())
                        Text("版本 1.1.39").font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section("本次更新") {
                Text("• v1.1.39：修复「设置页最下面几个设置不能打开」——v1.1.38 的 14 个分组卡片共享同一个 @State expanded: Set<String> 绑定并放在 LazyVStack 中，滚动到底部后点击会触发 withAnimation 修改共享集合→整个 body 重算→LazyVStack 重建 cell→点击手势被吞；现改为每个卡片自持 @State isExpanded、LazyVStack 改 VStack、跳转行改为整行可点的 SettingNavRow，底部「账号与登录 / 书签与下载管理 / 书源健康 / 数据 / 关于与更新」全部可正常展开与进入\n• v1.1.38：设置页按 5.8.1 真图重做——由平铺列表改为可折叠分组卡片（圆角白卡 + 标题 + 灰色摘要 + 右侧下拉箭头，默认全收起），首屏 9 组顺序与 5.8.1 一致：听书统计（今天 X 分钟 · 累计 Y 小时 Z 分）/ 外观 / 播放 / 搜索 / 内置源 / 电子书朗读 / 网盘 / 云同步 / MCP 插件开发；框架限制的 4 组展开给出明确说明不虚报；账号、书签与下载管理、书源健康、数据、关于与更新作为附加分组保留，功能不丢\n• v1.1.37：体积优化——剔除运行时用不到的 swiftmodule/Headers/dSYM 编译元数据，并对二进制 strip -x 去掉约 6MB 本地调试符号（入口类走 ObjC runtime 注册，不受影响，对齐官方插件）；包体积从约 3.9MB 降到约 1.6MB。\n• v1.1.36：更新机制对齐官方商店插件——updateURL 改为聚合 index.json（放 dist 分支 raw 直链、无跳转），宿主按已真机验证的「聚合索引」分支解析，下载走直链并做 SHA-256 完整性校验（商店插件同款），比 v1.1.35 的 GitHub Releases（302 跳转、无校验）更稳\n• v1.1.35：新增「插件内更新」——manifest 声明 updateURL 指向本仓库 GitHub Releases，CI 每次编译自动发布 Release（tag=v版本号、附件为 .gnoixplugin）。以后在 Gnoix「设置→插件管理」点「更新」即可自动下载安装新版本，无需再手动导入插件包\n• v1.1.34：修复「别的 App 前台抢占音频（电话/闹钟/音乐/视频）后，后台听书不能续播、锁屏点播放跳掉、必须切回前台才能播」——①中断结束恢复不再以 shouldResume 为门槛（别的 App 抢占时系统常返回 false，旧逻辑据此拒绝恢复，真机日志只有「中断开始」无「恢复」），改为中断前在播就无条件恢复，对齐音乐插件；②中断开始时同步把 isPlaying 与锁屏速率置为暂停，避免锁屏仍显示播放中、点播放反而走暂停分支；③系统连发多次中断开始用累积记录防止被覆盖；④恢复时重建音频会话/媒体键/完整锁屏信息/后台保活，中断发生在缓冲阶段则重新起播；⑤锁屏播放/暂停键改为明确的强播放/强暂停，不再走可能误判的 toggle；⑥回前台时对未消费的中断恢复意图兜底续播\n• v1.1.33：修复「被电话/闹钟打断后不能恢复播放」——此前未监听系统音频会话中断，来电挂起会话后播放器不会自动恢复（音乐插件靠此机制恢复）。现在监听 AVAudioSession.interruption：中断开始记下是否在播，结束后按系统建议重新激活会话并自动续播；打断前处于暂停态则不会被误唤醒\n• v1.1.32：修复「已听完的音频选过去想再听一遍却听不了」——播完的分集进度停在末尾，重新点播会 seek 到结尾立即跳走；现在识别为已听完分集时自动清除旧进度/标记并从第 0 秒重头播放，重听可正常续播，未听完分集的断点续播不受影响\n• v1.1.31：修复详情页「更多」菜单状态行集数重复显示（书源 status 自带集数时显示成「N集 · N集」），发现页详情同步修复；逐项核查右上角菜单 9 项功能均接通正常\n• v1.1.30：按用户要求移除「播放失败自动换源」——音频下载/解码失败时直接提示「音频加载失败/播放失败」，不再自动切到其他书源重试；删除 failoverProvider 注入与失败重试分支、SourceSwitchService 的换源方法（switchSource/listCandidates/resolve）。保留「下一集预热」（切集秒开）、源失败健康统计与测活；切源需用户手动操作\n• v1.1.29：按用户要求移除播放页右上角三个功能中的第一个「换源」入口——删除换源按钮（arrow.triangle.swap）、换源面板 Sheet 与相关状态变量；保留「书签」「整页目录」两个按钮；保留 SourceSwitchService 供自动换源/下一集预热/失败转移复用，仅移除手动换源 UI\n• v1.1.28：全盘补齐前几轮检查报告发现的所有问题点——①修复 openHistory 断链：宿主「打开历史」→书架「最近播放」；②半屏选集补搜索框+分段标签+倒序入口；③书籍行播放键独立，点播放不再误进详情；④删除死代码 showMoreMenu；⑤补「定时结束前渐弱」（最后10秒音量线性降到0）；⑥补「章节规则」（ChapterRuleSheet：正则匹配/只显示匹配/提取捕获组清洗/排除匹配）；⑦补「批量预缓存」（PrecacheSheet：从上次听过的下一集缓存N集，不入已下载列表）；⑧补「导航播报时压低音量」（系统 secondary audio hint）；⑨补「摇一摇重新计时」（ShakeDetector，CoreMotion）；音量增强已达500%\n• v1.1.27：按 5.8.1 IPA 源码核对已下载跳转——点已下载的书进该书整页详情目录（而非简化章节列表），详情页章节右侧显示橙色对勾✓并进入时从下载记录加载已下载集；对齐官方 DownloadedList.onTapGesture→BookDetailScreen\n• v1.1.26：已下载页对齐 5.8.1——从章节平铺列表改为按书聚合卡片（封面/书名/来源/已下载N集·大小·共M集/右侧垃圾桶删整本），顶部「共占用 X MB · 卸载应用时会一起删除」+「暂停全部」（可真实中断批量下载），点书卡片进该书章节列表；去掉多余标题栏\n• v1.1.25：修复「继续播放」串书导致从第一集开始——底部迷你条播别的书时，点另一本有记录的书继续播放，旧逻辑误用全局当前集URL匹配不到而回退第一集；现在当前集只有确实属于本书才优先，否则一律从本书最近播放记录续播\n• v1.1.24：修复播放按钮文案——按播放记录区分：没播放过显示「开始播放」，有播放记录才显示「继续播放」（对齐 5.8.1）；分流与页面结构不变\n• v1.1.23：按用户要求【不改分流】——恢复 v1.1.21 的分流路由（正在播的书→整页目录，没在播的书→BookDetailView），只把「没在播」进的 BookDetailView 页面本身改成 5.8.1 整页样式（封面/简介/继续播放/上次听到/共N集+准星搜索倒序/分段标签/无序号目录/底部仅迷你条），不再是无敌剑域旧封面页；分流逻辑一律不动\n• v1.1.22：曾误取消分流让所有书进整页（已撤销）\n• v1.1.21：恢复详情页分流——没在播的书进封面页\n• v1.1.20：详情页统一（已撤销）——曾误取消分流让所有书进同一整页\n• v1.1.19：全屏详情页补齐成 5.8.1 整页——顶部加封面/书名/作者/演播/状态/来源胶囊/简介/继续播放按钮/上次听到第N集，共N集+准星/搜索/倒序从导航栏移入页内，与分段标签/章节列表/底部迷你条合成一整页，完全对齐 5.8.1\n• v1.1.18：修正详情页方向看反——5.8.1 详情页实为「凡人修仙传」样式（继续播放/分段标签/共N集/章节无序号/准星定位/底部仅迷你条），撤销 v1.1.17 统一到封面详情页(无敌剑域样式)的改动，回退到播放态分流：书架点正在播的书/播放页右上角目录/半屏详情页 → 全屏整页目录(FullChapterListView)，未播的书 → 封面详情页\n• v1.1.17：详情页对齐 5.8.1 图1——书架点名/播放页右上角目录/半屏详情页三入口统一进封面详情页（封面/作者/演播/状态/开始播放/倒序显示/本书设置/搜索章节/带序号目录），撤销播放态分流与全屏目录详情页；详情页底部恢复宿主 TabBar，第一界面仍只留插件一行\n• v1.1.16：对齐 5.8.1 启动第一界面——有播放记录时底部常驻迷你播放条（暂停态，显示最近播放的集标题/书名|演播者，点播放才续播），不必先开「打开应用自动播放」；隐藏宿主全局 TabBar（音乐/小说/听书/红果/设置），第一界面只留插件一行（书架/发现/搜索/插件/设置）；书籍行去掉右侧多余箭头\n• v1.1.15：修复详情页重叠——从书架点名/半屏「详情页」push 进目录时关掉重复的底部迷你条、返回箭头与插件 TabBar，只保留底层那一份；播放页右上角全屏入口不受影响\n• v1.1.14：书架点名按播放状态分流——正在播放的书进全屏整页目录详情页，未播放的书进封面/作者/演播详情页；播放页右上角目录与半屏「详情页」保持进全屏目录\n• v1.1.13：统一详情页——书架点书名 / 播放页右上角目录 / 半屏目录「详情页」三入口进同一全屏整页目录；旧封面信息页的功能(换封面/刷新章节/搜索其它源/下载全部/按区间下载/本书设置/书签)并入「...」菜单\n• v1.1.12：半屏目录「详情页」一键直达对应书籍详情；移除播放页右上角重复的「123」播放队列入口\n• v1.1.11：拆分两个目录界面——「目录」胶囊=半屏目录(带序号/正在播第N集/详情页)，右上角列表=全屏整页目录(无序号/分段标签/下载箭头/底部迷你条/定位准星)，两者均对齐5.8.1；补「已听完」记录\n• v1.1.10：修复播放到第360集时选集面板不定位当前集、书架进度仍停在第1集——选集/详情页目录打开即自动滚动到当前集，书架与续播按钮改为按最近播放集显示\n• v1.1.9：书源主动批量测活（并发搜索所有源，实时显示可用/失败），对齐官方小说插件\n• v1.1.8：补齐后台播放——锁屏/控制中心信息+封面、系统媒体键(播放暂停/上下集/快进快退)、切后台保活，对齐官方音乐插件\n• v1.1.7：借鉴官方三插件补齐——播放失败自动换源 / 下一集音频预热 / 源失败统计+自动禁用 / 一键换源 / 播放队列 / 播放器皮肤 / 按剧集记住片头尾；书架胶囊描边对齐\n• v1.1.6：修复搜索并发崩溃(SIGTRAP)——WebView串行锁+超时安全降级\n• v1.1.5：书架按书名合并同名，进度并集/最近播放优先，不再堆重复\n• v1.1.4：播放页对齐官方——来源名标题/大封面/书名副标题/集数胶囊/已在书架/五键控制/片头尾\n• v1.1.3：搜索页对齐官方——平铺列表+橙色源徽章+验证胶囊+搜索进度，去大标题\n• v1.1.2：已下载页只显示主动下载章节，播放缓存不再混入\n• 自动播放下一集 / 上一集下一集 / 续播回退 / 跳过静音\n• 书架二级 tab（书架/最近播放/书签/已下载）+ 分类管理\n• 详情页：开始播放 / 作者演播状态 / 来源胶囊 / 分段标签 / 每集下载\n• 真实封面（多 Referer 重试 + 搜索兜底，对齐 CoverScraper）\n• 下载/本地文件/电台/账号/外观/单书设置/统计")
                    .font(.caption).foregroundColor(.secondary)
            }
            Section("功能说明") {
                Text("本插件对齐 ssts 5.8.1 的听书界面，源插件体系移植自 whykang/ssts。仅做听书内容管理；网盘、云同步、系统朗读、MCP、换图标等依赖独立 App 系统权限的功能不在插件范围内。")
                    .font(.caption).foregroundColor(.secondary)
            }
            Section("调试") {
                NavigationLink {
                    LogPageView()
                } label: {
                    Label("运行日志（\(registry.logs.count)）", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .navigationTitle("关于")
    }
}

private struct LogPageView: View {
    @EnvironmentObject private var registry: SourceRegistry
    var body: some View {
        List {
            if registry.logs.isEmpty {
                Text("暂无日志").foregroundColor(.secondary)
            } else {
                ForEach(registry.logs, id: \.self) { line in
                    Text(line).font(.caption2).monospaced().textSelection(.enabled)
                }
            }
        }
        .navigationTitle("运行日志")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("清空") { registry.clearLogs() }
            }
        }
    }
}
