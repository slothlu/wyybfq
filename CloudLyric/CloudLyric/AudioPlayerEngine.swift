import AVFoundation
import MediaPlayer
import SwiftUI

@MainActor
final class PlaybackClock: ObservableObject {
    @Published fileprivate(set) var seconds: Double = 0
}

@MainActor
final class AudioPlayerEngine: ObservableObject {
    @Published private(set) var track: NeteaseTrack?
    @Published private(set) var quality: AudioQuality?
    @Published private(set) var duration: Double = 0
    @Published private(set) var wantsPlayback = false
    @Published private(set) var isPlaying = false
    @Published private(set) var message: String?

    let clock = PlaybackClock()
    var onStateChange: (() -> Void)?
    var onClock: ((Double) -> Void)?
    var hasActiveSession: Bool { sessionActive }

    private let api: NeteaseAPIClient
    private let player = AVPlayer()
    private let audioSession = AVAudioSession.sharedInstance()
    private var sessionActive = false
    private var interruptedPlayback = false
    private var remote: [(MPRemoteCommand, Any)] = []
    private var notifications: [NSObjectProtocol] = []
    private var timeControl: NSKeyValueObservation?
    private var itemStatus: NSKeyValueObservation?
    private var itemDuration: NSKeyValueObservation?
    private var clockToken: Any?
    private var loading: Task<Void, Never>?
    private var queue: [NeteaseTrack] = []
    private var index = 0
    private var preferred: AudioQuality = .exhigh
    private var seekVersion = 0

    init(api: NeteaseAPIClient) {
        self.api = api
        listenForAudioEvents()
        bindRemoteCommands()
        timeControl = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.syncPlaybackState() }
        }
    }

    deinit {
        loading?.cancel()
        if let clockToken { player.removeTimeObserver(clockToken) }
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        for (command, token) in remote { command.removeTarget(token) }
    }

    func play(_ selected: NeteaseTrack, in tracks: [NeteaseTrack], preferred: AudioQuality) {
        if let position = tracks.firstIndex(where: { $0.id == selected.id }) {
            queue = tracks
            index = position
        } else {
            queue = [selected]
            index = 0
        }
        self.preferred = preferred
        loadCurrentTrack()
    }

    func toggle() { wantsPlayback ? pause() : resume() }

    func resume() {
        guard !wantsPlayback, track != nil else { return }
        guard player.currentItem != nil else {
            loadCurrentTrack()
            return
        }
        interruptedPlayback = false
        message = nil
        wantsPlayback = true
        startPlayer()
    }

    func pause() {
        interruptedPlayback = false
        pausePlayer(deactivate: true)
    }

    func stop() {
        pause()
        clearItem()
        queue.removeAll()
        index = 0
        track = nil
        message = nil
        publishState()
    }

    func advance() {
        guard index + 1 < queue.count else { stop(); return }
        index += 1
        loadCurrentTrack()
    }

    func previous() {
        if clock.seconds > 3 || index == 0 {
            seek(to: 0)
        } else {
            index -= 1
            loadCurrentTrack()
        }
    }

    func seek(to target: Double) {
        guard let item = player.currentItem, duration > 0, target.isFinite else { return }
        seekVersion += 1
        let version = seekVersion
        let position = min(max(0, target), duration)
        let tolerance = CMTime(seconds: 0.08, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak item] finished in
            guard finished else { return }
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, self.seekVersion == version else { return }
                self.updateClock(self.player.currentTime())
                self.publishNowPlaying()
            }
        }
    }

    private func loadCurrentTrack() {
        guard queue.indices.contains(index) else { return }
        // 切歌是同一段用户发起的播放，保留已激活的会话直到暂停、停止或加载失败。
        pausePlayer(deactivate: false, publish: false)
        clearItem()
        let selected = queue[index]
        track = selected
        duration = selected.durationSeconds
        wantsPlayback = true
        interruptedPlayback = false
        message = nil
        publishState()

        loading = Task { [weak self, api, preferred] in
            do {
                let stream = try await api.stream(trackID: selected.id, preferred: preferred)
                try Task.checkCancellation()
                guard let self, self.wantsPlayback else { return }
                self.loading = nil
                self.quality = stream.quality
                self.install(AVPlayerItem(url: stream.url))
                self.startPlayer()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    private func install(_ item: AVPlayerItem) {
        player.replaceCurrentItem(with: item)
        itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                if item.status == .failed {
                    self.fail(item.error?.localizedDescription ?? "音频加载失败。")
                } else if item.status == .readyToPlay {
                    self.updateDuration(from: item)
                }
            }
        }
        itemDuration = item.observe(\.duration, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.updateDuration(from: item) }
        }
    }

    private func updateDuration(from item: AVPlayerItem) {
        guard player.currentItem === item, item.duration.seconds.isFinite, item.duration.seconds > 0 else { return }
        duration = item.duration.seconds
        if isPlaying { updateClock(player.currentTime(), notify: false) }
        publishNowPlaying()
    }

    private func clearItem() {
        itemStatus = nil
        itemDuration = nil
        seekVersion += 1
        player.replaceCurrentItem(with: nil)
        clock.seconds = 0
        duration = 0
        quality = nil
    }

    private func startPlayer() {
        do {
            if !sessionActive {
                // 用户点播放、发出远程播放命令或允许的中断恢复时才激活。
                // 混音允许其他 App 保持原音量，启动与浏览页面时不占用音频会话。
                try audioSession.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try audioSession.setActive(true)
                sessionActive = true
            }
            player.play()
            syncPlaybackState()
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func pausePlayer(deactivate: Bool, publish: Bool = true) {
        loading?.cancel()
        loading = nil
        wantsPlayback = false
        player.pause()
        updateClock(player.currentTime(), notify: false)
        setActualPlayback(false)
        if deactivate, sessionActive {
            do {
                try audioSession.setActive(false, options: .notifyOthersOnDeactivation)
                sessionActive = false
            } catch {
                message = "音频会话释放失败：\(error.localizedDescription)"
            }
        }
        if publish { publishState() }
    }

    private func fail(_ text: String) {
        pausePlayer(deactivate: true, publish: false)
        clearItem()
        message = text
        publishState()
    }

    private func syncPlaybackState() {
        let actual = wantsPlayback && player.timeControlStatus == .playing
        setActualPlayback(actual)
        publishState()
    }

    private func setActualPlayback(_ actual: Bool) {
        guard actual != isPlaying else { return }
        isPlaying = actual
        if actual {
            // 每 250 ms 在本地对齐歌词和进度。暂停即移除观察器，不发送状态网络请求。
            clockToken = player.addPeriodicTimeObserver(
                forInterval: CMTime(value: 1, timescale: 4), queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isPlaying, self.wantsPlayback else { return }
                    self.updateClock(self.player.currentTime())
                }
            }
            updateClock(player.currentTime(), notify: false)
        } else if let clockToken {
            player.removeTimeObserver(clockToken)
            self.clockToken = nil
        }
    }

    private func updateClock(_ time: CMTime, notify: Bool = true) {
        guard time.seconds.isFinite else { return }
        clock.seconds = max(0, time.seconds)
        if notify { onClock?(clock.seconds) }
    }

    private func publishState() {
        publishNowPlaying()
        onStateChange?()
    }

    private func publishNowPlaying() {
        let canControl = track != nil
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.isEnabled = canControl && !wantsPlayback
        commands.pauseCommand.isEnabled = canControl && wantsPlayback
        commands.togglePlayPauseCommand.isEnabled = canControl
        commands.stopCommand.isEnabled = canControl
        commands.nextTrackCommand.isEnabled = canControl && index + 1 < queue.count
        commands.previousTrackCommand.isEnabled = canControl && player.currentItem != nil
        commands.changePlaybackPositionCommand.isEnabled = canControl && duration > 0 && player.currentItem != nil
        // 保持混音优先。锁屏是否选中本站为 Now Playing 由系统裁决。
        guard let track, player.currentItem != nil else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.name,
            MPMediaItemPropertyArtist: track.artistName,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.seconds,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func bindRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        add(commands.playCommand) { $0.resume() }
        add(commands.pauseCommand) { $0.pause() }
        add(commands.togglePlayPauseCommand) { $0.toggle() }
        add(commands.stopCommand) { $0.stop() }
        add(commands.nextTrackCommand) { $0.advance() }
        add(commands.previousTrackCommand) { $0.previous() }
        let seek = commands.changePlaybackPositionCommand
        seek.isEnabled = false
        let token = seek.addTarget { [weak self] event in
            guard let self, let position = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = position.positionTime
            Task { @MainActor in self.seek(to: seconds) }
            return .success
        }
        remote.append((seek, token))
    }

    private func add(_ command: MPRemoteCommand, action: @escaping @MainActor (AudioPlayerEngine) -> Void) {
        command.isEnabled = false
        let token = command.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in action(self) }
            return .success
        }
        remote.append((command, token))
    }

    private func listenForAudioEvents() {
        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                Task { @MainActor in self?.handleInterruption(type, options: options) }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable,
                      let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
                else { return }
                let headphones: [AVAudioSession.Port] = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .usbAudio]
                guard previous.outputs.contains(where: { headphones.contains($0.portType) }) else { return }
                Task { @MainActor in
                    guard let self, self.wantsPlayback || self.interruptedPlayback else { return }
                    self.pause()
                }
            },
            center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
                guard let item = note.object as? AVPlayerItem else { return }
                Task { @MainActor in
                    guard let self, self.player.currentItem === item, self.wantsPlayback else { return }
                    self.advance()
                }
            },
            center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] note in
                guard let item = note.object as? AVPlayerItem else { return }
                Task { @MainActor in
                    guard let self, self.player.currentItem === item else { return }
                    self.fail("音频播放中断。请重试。")
                }
            }
        ]
    }

    private func handleInterruption(_ rawType: UInt, options: UInt) {
        switch AVAudioSession.InterruptionType(rawValue: rawType) {
        case .began?:
            interruptedPlayback = wantsPlayback || interruptedPlayback
            // 系统已经停用会话。保留恢复意图，由 shouldResume 决定后续。
            sessionActive = false
            pausePlayer(deactivate: false)
        case .ended?:
            let resumeAllowed = interruptedPlayback && AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            interruptedPlayback = false
            if resumeAllowed { resume() }
        default: break
        }
    }
}
