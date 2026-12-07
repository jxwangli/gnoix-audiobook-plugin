import SwiftUI

/// 【v1.5.0】收听统计：对齐 5.8.1 ListenStatsCard。
/// 展示今日/本周/累计收听时长，以及书架书籍数、已听集数、完成书籍数。
struct StatsView: View {
    @EnvironmentObject private var stats: ListenStatsStore
    @EnvironmentObject private var library: LibraryStore

    private var listenedEpisodes: Int {
        library.items.reduce(0) { total, item in
            total + item.episodeProgress.values.filter { $0 > 0 }.count
        }
    }

    private var finishedBooks: Int { library.items.filter { $0.isFinished }.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // 时长卡片
                    HStack(spacing: 0) {
                        StatCell(title: "今日", value: fmtDur(stats.todaySeconds), color: .orange)
                        Divider().frame(height: 40)
                        StatCell(title: "本周", value: fmtDur(stats.weekSeconds), color: .blue)
                        Divider().frame(height: 40)
                        StatCell(title: "累计", value: fmtDur(stats.totalSeconds), color: .green)
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(14)

                    // 收听概览
                    VStack(alignment: .leading, spacing: 12) {
                        Text("收听概览").font(.headline)
                        StatRow(icon: "books.vertical", title: "书架书籍", value: "\(library.items.count) 本")
                        StatRow(icon: "headphones", title: "已听集数", value: "\(listenedEpisodes) 集")
                        StatRow(icon: "checkmark.circle", title: "已听完", value: "\(finishedBooks) 本")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(14)

                    Text("统计基于本机播放记录，仅保存在此设备。")
                        .font(.caption2).foregroundColor(.secondary)
                }
                .padding()
            }
            .navigationTitle("收听统计")
        }
    }

    private func fmtDur(_ t: TimeInterval) -> String {
        let total = Int(t)
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 { return "\(h)小时\(m)分" }
        return "\(m)分钟"
    }
}

private struct StatCell: View {
    let title: String
    let value: String
    let color: Color
    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.title3.bold()).foregroundColor(color).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct StatRow: View {
    let icon: String
    let title: String
    let value: String
    var body: some View {
        HStack {
            Image(systemName: icon).foregroundColor(.orange).frame(width: 24)
            Text(title).font(.subheadline)
            Spacer()
            Text(value).font(.subheadline).foregroundColor(.secondary)
        }
    }
}
