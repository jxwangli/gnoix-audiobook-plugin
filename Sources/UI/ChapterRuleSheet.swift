import SwiftUI

/// 【v1.1.28】章节规则 Sheet（对齐 5.8.1 ChapterRuleSheet）。
/// 用自定义正则匹配章节标题，支持：只显示匹配 / 提取捕获组作标题(清洗) / 排除匹配。
/// 只影响目录显示，不改章节 URL，播放/下载/进度不受影响。
struct ChapterRuleSheet: View {
    let itemID: String
    let bookTitle: String
    let episodes: [SstsEpisode]
    @ObservedObject private var ruleStore = ChapterRuleStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ChapterRule = ChapterRule()
    @State private var patternText = ""

    private var preview: (matched: Int, total: Int, samples: [String]) {
        ruleStore.preview(draft, on: episodes)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("规则模式") {
                    Picker("处理方式", selection: $draft.mode) {
                        Text("关闭（显示全部）").tag(0)
                        Text("只显示匹配的章节").tag(1)
                        Text("提取捕获组作标题（清洗）").tag(2)
                        Text("排除匹配的章节").tag(3)
                    }
                    Toggle("忽略大小写", isOn: $draft.caseInsensitive)
                }

                Section("正则表达式") {
                    TextField("如：第(\\d+)集", text: $patternText)
                        .autocapitalization(.none).disableAutocorrection(true)
                        .font(.system(.body, design: .monospaced))
                    if draft.mode == 2 {
                        Stepper("取第 \(draft.captureGroup) 个捕获组（0=整段）",
                                value: $draft.captureGroup, in: 0...5)
                    }
                    Text("正则只作用于章节标题。示例：第(\\d+)集 提取集号；(广告|预告) 排除预告。")
                        .font(.caption2).foregroundColor(.secondary)
                }

                Section {
                    let p = preview
                    HStack {
                        Text("匹配结果").font(.subheadline.bold())
                        Spacer()
                        Text("\(p.matched) / \(p.total) 集")
                            .font(.caption).foregroundColor(ruleStore.isValid(draft) ? .orange : .red)
                    }
                    ForEach(p.samples, id: \.self) { s in
                        Text(s).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                    }
                    if draft.pattern.isEmpty || draft.mode == 0 {
                        Text("输入正则并选择处理方式后显示预览。").font(.caption2).foregroundColor(.secondary)
                    } else if !ruleStore.isValid(draft) {
                        Text("正则表达式无效，请检查语法。").font(.caption2).foregroundColor(.red)
                    } else if preview.matched == 0 {
                        Text("没有章节匹配该正则。").font(.caption2).foregroundColor(.secondary)
                    }
                } header: {
                    Text("实时预览")
                }

                Section {
                    Button("保存规则") {
                        ruleStore.setRule(draft, for: itemID)
                        dismiss()
                    }
                    .disabled(draft.mode != 0 && !ruleStore.isValid(draft))
                    if ruleStore.rules[itemID] != nil {
                        Button(role: .destructive) {
                            ruleStore.clearRule(for: itemID)
                            dismiss()
                        } label: {
                            Label("清除本书规则（恢复全部章节）", systemImage: "arrow.counterclockwise")
                        }
                    }
                }
            }
            .navigationTitle("章节规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .onAppear {
                draft = ruleStore.rule(for: itemID)
                patternText = draft.pattern
            }
            .onChange(of: patternText) { newValue in draft.pattern = newValue }
        }
        .presentationDetents([.medium, .large])
    }
}
