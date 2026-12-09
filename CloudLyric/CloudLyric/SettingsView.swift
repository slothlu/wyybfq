import SwiftUI

enum SecondaryLyrics: String, CaseIterable, Identifiable {
    case translation, romanization, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .translation: return "翻译"
        case .romanization: return "罗马音"
        case .none: return "关闭"
        }
    }

    func text(for cue: LyricCue?) -> String? {
        switch self {
        case .translation: return cue?.translation
        case .romanization: return cue?.romanization
        case .none: return nil
        }
    }
}

@MainActor
struct SettingsView: View {
    @ObservedObject var login: QRLoginController
    @Binding var quality: AudioQuality
    @Binding var floating: Bool
    @Binding var live: Bool
    @Binding var secondary: SecondaryLyrics
    @Binding var path: QRLoginPath
    let liveMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("播放") {
                    Picker("首选音质", selection: $quality) {
                        ForEach(AudioQuality.allCases) { Text($0.title).tag($0) }
                    }
                    Label("与其他 App 混音", systemImage: "speaker.wave.2")
                }
                Section("歌词") {
                    Toggle("App 内悬浮歌词", isOn: $floating)
                    if #available(iOS 16.1, *) {
                        Toggle("灵动岛与锁屏歌词", isOn: $live)
                        if live {
                            Text("歌词切换时提交当前行与下一行，显示时机由系统决定。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if let liveMessage { Text(liveMessage).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Picker("副歌词", selection: $secondary) {
                        ForEach(SecondaryLyrics.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section("账户") {
                    if let account = login.account {
                        LabeledContent("已登录", value: account.nickname)
                    }
                    Picker("下次扫码使用", selection: $path) {
                        ForEach(QRLoginPath.allCases) { Text($0.title).tag($0) }
                    }
                    Button("退出登录", role: .destructive) { login.signOut() }
                        .disabled(login.isBusy)
                    if !login.status.isEmpty, login.status != "已登录" {
                        Text(login.status).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text("第三方客户端，仅供学习").foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(CloudTheme.canvas)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
