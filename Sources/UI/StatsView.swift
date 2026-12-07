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

                    // 【v1.3.0】近 7 天柱状图（对齐官方 ListenStatsCard）
                    VStack(alignment: .leading, spacing: 10) {
                        Text("近 7 天").font(.headline)
                        HStack(alignment: .bottom, spacing: 6) {
                            ForEach(Array(stats.last7Days.enumerated()), id: \.element.day) { _, d in
                                VStack(spacing: 4) {
                                    if d.seconds > 0 {
                                        Text(fmtShort(d.seconds)).font(.caption2).foregroundColor(.secondary)
                                    }
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(Color.orange.opacity(d.seconds > 0 ? 0.9 : 0.25))
                                        .frame(width: 28, height: barHeight(d.seconds))
                                    Text(weekdayLabel(d.day)).font(.caption2).foregroundColor(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(height: 130)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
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

    /// 【v1.3.0】柱状图高度：以 7 天最大值为基准，最小 6pt。
    private func barHeight(_ seconds: Double) -> CGFloat {
        let maxS = stats.last7Days.map { $0.seconds }.max() ?? 0
        guard maxS > 0 else { return 6 }
        return CGFloat(max(6, 90 * seconds / maxS))
    }

    private func fmtShort(_ t: TimeInterval) -> String {
        let m = Int(t) / 60
        return m > 0 ? "\(m)m" : "\(Int(t))s"
    }

    private func weekdayLabel(_ day: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: day) else { return "" }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        if d == today { return "今天" }
        let w = Calendar.current.component(.weekday, from: d)
        return ["日", "一", "二", "三", "四", "五", "六"][max(0, min(6, w - 1))]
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
