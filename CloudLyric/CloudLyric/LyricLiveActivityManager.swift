import ActivityKit
import Foundation

@MainActor
@available(iOS 16.1, *)
final class LyricLiveActivityManager {
    private typealias ActivityType = Activity<LyricActivityAttributes>
    private typealias State = LyricActivityAttributes.ContentState

    private var activity: ActivityType?
    private var trackID: Int64?
    private var lastSeenTrackID: Int64?
    private var dismissedTrackID: Int64?
    private var lastRequestedLine: String?
    private var pending: State?
    private var updates: Task<Void, Never>?
    private var updateVersion = 0
    private var attemptedTrackID: Int64?
    var onError: ((String) -> Void)?

    init() {
        let orphaned = ActivityType.activities
        Task {
            for activity in orphaned { await Self.finish(activity) }
        }
    }

    func sync(track: NeteaseTrack?, current: String, next: String, playing: Bool, progress: Double,
              enabled: Bool, foreground: Bool) {
        guard enabled, let track else {
            end()
            dismissedTrackID = nil
            attemptedTrackID = nil
            lastSeenTrackID = nil
            return
        }
        if lastSeenTrackID != track.id {
            attemptedTrackID = nil
            dismissedTrackID = nil
            lastSeenTrackID = track.id
            end()
        }
        if let activity, activity.activityState == .dismissed || activity.activityState == .ended {
            dismissedTrackID = trackID
            end()
        }
        let attributes = LyricActivityAttributes(song: LyricActivityAttributes.boundedText(track.name, bytes: 220),
                                                 artist: LyricActivityAttributes.boundedText(track.artistName, bytes: 220),
                                                 coverHue: track.coverHue)
        let state = State(currentLine: displayText(current, budget: 650, fallback: "♪"),
                          nextLine: displayText(next, budget: 650, fallback: ""),
                          isPlaying: playing,
                          progress: progress.isFinite ? min(1, max(0, progress)) : 0)

        if activity == nil {
            guard foreground, playing, dismissedTrackID != track.id, attemptedTrackID != track.id else { return }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            // request 仅在前台的实际播放开始之后执行，背景续播等 App 回到前台再建立活动。
            do {
                attemptedTrackID = track.id
                if #available(iOS 16.2, *) {
                    activity = try ActivityType.request(attributes: attributes,
                                                        content: .init(state: state, staleDate: nil),
                                                        pushType: nil)
                } else {
                    activity = try ActivityType.request(attributes: attributes, contentState: state, pushType: nil)
                }
                trackID = track.id
                lastRequestedLine = state.currentLine
            } catch {
                onError?("灵动岛歌词启动失败：\(error.localizedDescription)")
            }
            return
        }

        // ActivityKit 会对后台本地更新节流。只推送不同的当前行，合并等待中的更新。
        guard playing, state.currentLine != lastRequestedLine, let activity else { return }
        lastRequestedLine = state.currentLine
        pending = state
        guard updates == nil else { return }
        let version = updateVersion
        updates = Task { [weak self] in
            while let self, !Task.isCancelled, self.updateVersion == version, let state = self.pending {
                self.pending = nil
                if #available(iOS 16.2, *) {
                    await activity.update(.init(state: state, staleDate: nil))
                } else {
                    await activity.update(using: state)
                }
            }
            if let self, self.updateVersion == version { self.updates = nil }
        }
    }

    private func displayText(_ line: String, budget: Int, fallback: String) -> String {
        // 上限按 UTF-8 字节计算，留足 JSON 转义、静态属性和系统封装所需空间。
        let text = LyricActivityAttributes.boundedText(line, bytes: budget)
        return text.isEmpty ? fallback : text
    }

    private func end() {
        let running = updates
        updateVersion += 1
        running?.cancel()
        updates = nil
        pending = nil
        lastRequestedLine = nil
        trackID = nil
        guard let activity else { return }
        self.activity = nil
        Task {
            await running?.value
            await Self.finish(activity)
        }
    }

    private static func finish(_ activity: ActivityType) async {
        if #available(iOS 16.2, *) {
            await activity.end(nil, dismissalPolicy: .immediate)
        } else {
            await activity.end(dismissalPolicy: .immediate)
        }
    }
}
