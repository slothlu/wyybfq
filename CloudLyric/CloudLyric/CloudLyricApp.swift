import Combine
import SwiftUI

@main
@MainActor
struct CloudLyricApp: App {
    @StateObject private var model = PlayerCoordinator()
    var body: some Scene {
        WindowGroup {
            CloudRootView(model: model, login: model.login)
                .preferredColorScheme(.dark)
                .tint(CloudTheme.accent)
        }
    }
}

enum CloudTheme {
    static let canvas = Color(red: 0.070, green: 0.059, blue: 0.085)
    static let accent = Color(red: 1, green: 0.53, blue: 0.42)
}

@MainActor
final class PlayerCoordinator: ObservableObject {
    let api: NeteaseAPIClient
    let login: QRLoginController
    let engine: AudioPlayerEngine
    let lyrics: LyricSyncController
    let pip: PiPLyricRenderer

    @Published var showPlayer = false
    @Published private(set) var liveMessage: String?
    private let liveStorage: AnyObject?
    private var isForeground = false
    private var liveEnabled = false
    private var secondary: SecondaryLyrics = .translation

    init() {
        let api = NeteaseAPIClient()
        self.api = api
        login = QRLoginController(api: api)
        engine = AudioPlayerEngine(api: api)
        lyrics = LyricSyncController(api: api)
        pip = PiPLyricRenderer()
        if #available(iOS 16.1, *) {
            liveStorage = LyricLiveActivityManager()
        } else {
            liveStorage = nil
        }
        engine.onStateChange = { [weak self] in self?.playbackChanged() }
        engine.onClock = { [weak self] seconds in self?.lyrics.sync(to: seconds) }
        lyrics.onLineChange = { [weak self] in self?.publishLyrics() }
        pip.onPlaybackCommand = { [weak self] playing in
            if playing { self?.engine.resume() } else { self?.engine.pause() }
        }
        pip.onRestoreInterface = { [weak self] in self?.showPlayer = true }
        if #available(iOS 16.1, *), let activity = liveStorage as? LyricLiveActivityManager {
            activity.onError = { [weak self] in self?.liveMessage = $0 }
        }
    }

    func configure(foreground: Bool, live: Bool, secondary: SecondaryLyrics) {
        isForeground = foreground
        if live != liveEnabled { liveMessage = nil }
        liveEnabled = live
        self.secondary = secondary
        publishLyrics()
    }

    func stop() {
        showPlayer = false
        engine.stop()
    }

    func togglePiP() {
        if pip.active { pip.stop() } else { pip.start(hasActiveAudioSession: engine.hasActiveSession) }
    }

    private func playbackChanged() {
        pip.setPlaying(engine.isPlaying)
        lyrics.configure(trackID: engine.track?.id, playing: engine.isPlaying, time: engine.clock.seconds)
        if engine.track == nil { pip.reset() }
        publishLyrics()
    }

    private func publishLyrics() {
        let current = lyrics.current?.text ?? ""
        pip.present(text: current, secondary: secondary.text(for: lyrics.current))
        if #available(iOS 16.1, *), let activity = liveStorage as? LyricLiveActivityManager {
            let progress = engine.duration > 0 ? engine.clock.seconds / engine.duration : 0
            let activityTrack = engine.message != nil && !engine.wantsPlayback ? nil : engine.track
            activity.sync(track: activityTrack, current: current, next: lyrics.next?.text ?? "",
                          playing: engine.isPlaying, progress: progress,
                          enabled: liveEnabled, foreground: isForeground)
        }
    }
}

@MainActor
private struct CloudRootView: View {
    @ObservedObject var model: PlayerCoordinator
    @ObservedObject var login: QRLoginController
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(QRLoginPath.preference) private var path: QRLoginPath = .plain
    @AppStorage("preferredQuality") private var quality: AudioQuality = .exhigh
    @AppStorage("floatingLyrics") private var floating = false
    @AppStorage("liveLyrics") private var live = false
    @AppStorage("secondaryLyrics") private var secondary: SecondaryLyrics = .translation

    var body: some View {
        Group {
            if let account = login.account {
                PlayerShell(model: model, account: account, engine: model.engine, lyrics: model.lyrics,
                            quality: $quality, floating: $floating, live: $live, secondary: $secondary, path: $path)
                    .id(account.id)
            } else {
                LoginScreen(login: login, path: $path)
            }
        }
        .background(CloudTheme.canvas.ignoresSafeArea())
        .onAppear(perform: applyPreferences)
        .onChange(of: scenePhase) { _ in applyPreferences() }
        .onChange(of: live) { _ in applyPreferences() }
        .onChange(of: secondary) { _ in applyPreferences() }
        .onChange(of: login.account?.id) { if $0 == nil { model.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: .neteaseSessionExpired).receive(on: RunLoop.main)) { _ in
            login.sessionExpired()
        }
    }

    private func applyPreferences() {
        login.setForeground(scenePhase != .background)
        model.configure(foreground: scenePhase == .active, live: live, secondary: secondary)
    }
}

@MainActor
private struct LoginScreen: View {
    @ObservedObject var login: QRLoginController
    @Binding var path: QRLoginPath
    @State private var showingKeyLogin = false

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                panel.padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geometry.size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RadialGradient(colors: [CloudTheme.accent.opacity(0.22), CloudTheme.canvas],
                           center: .top, startRadius: 8, endRadius: 410)
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showingKeyLogin, onDismiss: login.cancelKeyLogin) {
            KeyLoginSheet(login: login)
        }
    }

    private var panel: some View {
        VStack(spacing: 20) {
            Image(systemName: "waveform")
                .font(.system(size: 33, weight: .semibold))
                .foregroundStyle(CloudTheme.accent)
                .frame(width: 72, height: 72)
                .background(CloudTheme.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 24))
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("云音播放器").font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text("第三方客户端，仅供学习").font(.subheadline).foregroundStyle(.secondary)
            }

            if let image = login.qrImage {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 190, height: 190)
                    .padding(16)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel("网易云音乐登录二维码")
            } else if login.isBusy {
                ProgressView()
                    .frame(height: 54)
            }

            Text(login.status)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .font(.subheadline)
                .accessibilityAddTraits(.updatesFrequently)

            Picker("接口路径", selection: $path) {
                ForEach(QRLoginPath.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: path) { newPath in
                if login.qrImage != nil || login.isRequestingCode { login.newCode(using: newPath) }
            }

            Button {
                login.newCode(using: path)
            } label: {
                Text(login.isRequestingCode ? "正在获取二维码…" : (login.qrImage == nil ? "获取登录二维码" : "换一个二维码"))
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                    .foregroundStyle(CloudTheme.canvas)
            }
            .buttonStyle(.borderedProminent)
            .disabled(login.isRequestingCode || login.isSigningInWithKey)

            Button("使用 MUSIC_U 登录") {
                login.beginKeyLogin()
                showingKeyLogin = true
            }
            .buttonStyle(.bordered)

            if !login.isBusy, login.qrImage == nil {
                Button("重新检查本机登录状态") { login.restore() }
                    .font(.footnote)
            }
        }
        .padding(.horizontal, 26)
        .frame(maxWidth: 390)
    }
}

@MainActor
private struct KeyLoginSheet: View {
    @ObservedObject var login: QRLoginController
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("MUSIC_U", text: $input)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()
                        .disabled(login.isSigningInWithKey)
                        .onSubmit { submit() }
                } footer: {
                    Text("可粘贴 MUSIC_U 的值或完整的 MUSIC_U=… 项。请勿分享此凭据。")
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        if login.isSigningInWithKey {
                            ProgressView("正在验证…")
                        } else {
                            Text("验证并登录")
                        }
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || login.isSigningInWithKey)

                    if let message = login.keyLoginError {
                        Text(message).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("MUSIC_U 登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func submit() {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        login.signInWithKey(input)
    }
}

@MainActor
private struct PlayerShell: View {
    enum Page: String, CaseIterable, Identifiable {
        case library = "音乐库", search = "搜索", settings = "设置"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .library: return "music.note.list"
            case .search: return "magnifyingglass"
            case .settings: return "gearshape"
            }
        }
    }

    @ObservedObject var model: PlayerCoordinator
    let account: NeteaseAccount
    @ObservedObject var engine: AudioPlayerEngine
    @ObservedObject var lyrics: LyricSyncController
    @Binding var quality: AudioQuality
    @Binding var floating: Bool
    @Binding var live: Bool
    @Binding var secondary: SecondaryLyrics
    @Binding var path: QRLoginPath
    @State private var page: Page = .library

    private var panelVisible: Bool { floating && engine.track != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Page.allCases) { destination in
                    Button {
                        model.showPlayer = false
                        page = destination
                    } label: {
                        Label(destination.rawValue, systemImage: destination.symbol)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(page == destination && !model.showPlayer ? CloudTheme.accent.opacity(0.14) : .clear,
                                        in: RoundedRectangle(cornerRadius: 13))
                            .foregroundStyle(page == destination && !model.showPlayer ? CloudTheme.accent : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == destination && !model.showPlayer ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 4)

            Group {
                if model.showPlayer, let track = engine.track {
                    NowPlayingView(track: track, engine: engine, lyrics: lyrics, secondary: secondary) {
                        model.showPlayer = false
                    }
                } else {
                    switch page {
                    case .library: PlaylistView(api: model.api, account: account, play: play)
                    case .search: SearchView(api: model.api, play: play)
                    case .settings:
                        SettingsView(login: model.login, quality: $quality, floating: $floating, live: $live,
                                     secondary: $secondary, path: $path, liveMessage: model.liveMessage)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            if let track = engine.track {
                MiniPlayer(track: track, engine: engine, pip: model.pip,
                           open: { model.showPlayer.toggle() }, togglePiP: model.togglePiP)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
            }
        }
        .padding(.bottom, panelVisible ? 94 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if panelVisible {
                FloatingLyricView(primary: lyrics.current?.text ?? "", secondary: secondary.text(for: lyrics.current))
            }
        }
    }

    private func play(_ track: NeteaseTrack, in tracks: [NeteaseTrack]) {
        engine.play(track, in: tracks, preferred: quality)
    }
}

struct TrackCover: View {
    let hue: Double
    let size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.23)
            .fill(LinearGradient(colors: [
                Color(hue: hue, saturation: 0.49, brightness: 0.63),
                Color(hue: hue, saturation: 0.53, brightness: 0.24)
            ], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
            }
            .accessibilityHidden(true)
    }
}

@MainActor
private struct MiniPlayer: View {
    let track: NeteaseTrack
    @ObservedObject var engine: AudioPlayerEngine
    @ObservedObject var pip: PiPLyricRenderer
    let open: () -> Void
    let togglePiP: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                Button(action: open) {
                    HStack(spacing: 9) {
                        ZStack {
                            TrackCover(hue: track.coverHue, size: 43)
                            if pip.supported {
                                PiPLyricSurface(layer: pip.layer)
                                    .frame(width: 58, height: 40)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .accessibilityHidden(true)
                                if !pip.hasFrame {
                                    Image(systemName: "music.note").foregroundStyle(CloudTheme.accent)
                                }
                            }
                        }
                        .allowsHitTesting(false)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(track.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(track.artistName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开播放页")
                if pip.supported {
                    Button(action: togglePiP) {
                        Image(systemName: pip.active ? "pip.exit" : "pip.enter")
                            .font(.system(size: 19, weight: .medium))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(CloudTheme.accent)
                    .disabled(pip.starting || (!engine.isPlaying && !pip.active))
                    .accessibilityLabel(pip.active ? "关闭桌面歌词" : "打开桌面歌词")
                }
                Button { engine.toggle() } label: {
                    Image(systemName: engine.wantsPlayback ? "pause.fill" : "play.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(engine.wantsPlayback ? "暂停" : "播放")
            }
            if let message = engine.message ?? pip.message {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.08)).allowsHitTesting(false) }
    }
}

@MainActor
private struct NowPlayingView: View {
    let track: NeteaseTrack
    @ObservedObject var engine: AudioPlayerEngine
    @ObservedObject var lyrics: LyricSyncController
    let secondary: SecondaryLyrics
    let close: () -> Void
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Group {
            if verticalSizeClass == .compact {
                HStack(spacing: 24) {
                    controls.frame(maxWidth: 290)
                    lyricList.frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 10) {
                    controls
                    lyricList
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }

    private var controls: some View {
        VStack(spacing: 7) {
            HStack(spacing: 13) {
                TrackCover(hue: track.coverHue, size: 62)
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.name).font(.title3.bold()).lineLimit(1)
                    Text(engine.quality.map { track.artistName + " · " + $0.title } ?? track.artistName)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button(action: close) {
                    Image(systemName: "chevron.down").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起播放页")
            }
            ProgressScrubber(clock: engine.clock, duration: engine.duration, seek: engine.seek)
            HStack(spacing: 13) {
                Button { engine.previous() } label: { control("backward.end.fill") }
                    .accessibilityLabel("上一首")
                Button { engine.toggle() } label: { control(engine.wantsPlayback ? "pause.fill" : "play.fill") }
                    .accessibilityLabel(engine.wantsPlayback ? "暂停" : "播放")
                Button { engine.advance() } label: { control("forward.end.fill") }
                    .accessibilityLabel("下一首")
                Button { engine.stop() } label: { control("stop.fill") }
                    .accessibilityLabel("停止播放")
            }
            .buttonStyle(.plain)
            .foregroundStyle(CloudTheme.accent)
        }
    }

    @ViewBuilder
    private var lyricList: some View {
        if lyrics.cues.isEmpty {
            Text(lyrics.message ?? "♪")
                .font(.headline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(lyrics.cues, id: \.timestamp) { cue in
                            if !cue.text.isEmpty {
                                Button { engine.seek(to: Double(cue.timestamp) / 1_000) } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(cue.text)
                                            .font(.headline)
                                            .foregroundStyle(lyrics.current?.timestamp == cue.timestamp ? Color.white : Color.secondary)
                                        if let line = secondary.text(for: cue) {
                                            Text(line).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 3)
                                }
                                .buttonStyle(.plain)
                                .id(cue.timestamp)
                            }
                        }
                    }
                }
                .onChange(of: lyrics.current?.timestamp) { time in
                    if let time { withAnimation(.easeOut(duration: 0.22)) { reader.scrollTo(time, anchor: .center) } }
                }
            }
        }
    }

    private func control(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: .semibold))
            .frame(width: 46, height: 44)
    }
}

@MainActor
private struct ProgressScrubber: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    let seek: (Double) -> Void
    @State private var draft: Double?
    @State private var editing = false

    var body: some View {
        let maximum = max(1, duration)
        let position = min(maximum, max(0, draft ?? clock.seconds))
        Slider(value: Binding(get: { position }, set: { value in
            if editing { draft = value } else { seek(value) }
        }), in: 0...maximum, onEditingChanged: { editing in
            self.editing = editing
            if editing { draft = position }
            else if let draft { seek(draft); self.draft = nil }
        })
        .disabled(duration <= 0)
        .accessibilityLabel("播放进度")
        .accessibilityValue(time(position))
        HStack {
            Text(time(position))
            Spacer()
            Text(time(duration))
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private func time(_ seconds: Double) -> String {
        let total = Int(min(max(0, seconds), 359_999))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
