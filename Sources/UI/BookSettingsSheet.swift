import SwiftUI

/// 【v1.5.0】单书设置：对齐 5.8.1 BookSettingsSheet。
/// 倍速、跳过片头片尾、自定义封面、备注，均按书单独覆盖。
struct BookSettingsSheet: View {
    let itemID: String
    let bookTitle: String
    let defaultCover: String
    @EnvironmentObject private var bookPrefs: BookPrefsStore
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    private var pref: BookPreference { bookPrefs.pref(for: itemID) }

    var body: some View {
        NavigationStack {
            Form {
                Section("播放") {
                    Stepper("本书倍速：\(speedText)", value: Binding(
                        get: { pref.speed == 0 ? Int(settings.defaultSpeed * 10) : Int(pref.speed * 10) },
                        set: { tenths in
                            bookPrefs.update(id: itemID) { p in p.speed = Float(tenths) / 10.0 }
                        }
                    ), in: 5...30)
                    Button("倍速跟随全局") {
                        bookPrefs.update(id: itemID) { p in p.speed = 0 }
                    }.foregroundColor(.secondary)
                }

                Section("跳过片头片尾（覆盖全局）") {
                    Stepper("片头：\(introText)", value: Binding(
                        get: { max(pref.skipIntro, 0) },
                        set: { v in bookPrefs.update(id: itemID) { p in p.skipIntro = v } }
                    ), in: 0...300, step: 5)
                    Button("片头跟随全局（\(settings.skipIntro)s）") {
                        bookPrefs.update(id: itemID) { p in p.skipIntro = -1 }
                    }.font(.caption).foregroundColor(.secondary)

                    Stepper("片尾：\(outroText)", value: Binding(
                        get: { max(pref.skipOutro, 0) },
                        set: { v in bookPrefs.update(id: itemID) { p in p.skipOutro = v } }
                    ), in: 0...300, step: 5)
                    Button("片尾跟随全局（\(settings.skipOutro)s）") {
                        bookPrefs.update(id: itemID) { p in p.skipOutro = -1 }
                    }.font(.caption).foregroundColor(.secondary)
                }

                Section("封面") {
                    TextField("自定义封面 URL（留空用默认）", text: Binding(
                        get: { pref.coverOverride },
                        set: { v in bookPrefs.update(id: itemID) { p in p.coverOverride = v } }
                    ))
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    let cover = pref.coverOverride.isEmpty ? defaultCover : pref.coverOverride
                    if !cover.isEmpty {
                        AsyncImage(url: URL(string: cover)) { phase in
                            switch phase {
                            case .success(let img): img.resizable().scaledToFit()
                            default: Color.gray.opacity(0.15).overlay(Image(systemName: "book"))
                            }
                        }
                        .frame(width: 70, height: 95).clipped().cornerRadius(6)
                    }
                }

                Section("备注") {
                    TextField("给这本书写点备注", text: Binding(
                        get: { pref.note },
                        set: { v in bookPrefs.update(id: itemID) { p in p.note = v } }
                    ), axis: .vertical).lineLimit(2...5)
                }

                Section {
                    Button {
                        library.markFinished(itemID)
                        dismiss()
                    } label: {
                        Label("标记为已听完", systemImage: "checkmark.circle")
                    }
                }
            }
            .navigationTitle("本书设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var speedText: String {
        let v = pref.speed == 0 ? settings.defaultSpeed : pref.speed
        return String(format: "%.1fx", v)
    }
    private var introText: String {
        pref.skipIntro < 0 ? "跟随全局 \(settings.skipIntro)s" : "\(pref.skipIntro)s"
    }
    private var outroText: String {
        pref.skipOutro < 0 ? "跟随全局 \(settings.skipOutro)s" : "\(pref.skipOutro)s"
    }
}
