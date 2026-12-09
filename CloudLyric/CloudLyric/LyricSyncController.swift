import Foundation
import SwiftUI

struct LyricCue: Equatable {
    var timestamp: Int
    var text: String
    var translation: String?
    var romanization: String?
}

struct LyricTimeline {
    let cues: [LyricCue]
    private static let timestamp = try! NSRegularExpression(pattern: #"\[(\d+):(\d{1,2})(?:[.:](\d{1,3}))?\]"#)
    private static let offset = try! NSRegularExpression(pattern: #"\[offset:\s*([+-]?\d+)\]"#, options: .caseInsensitive)

    init(_ lyrics: NeteaseLyrics) {
        let original = Self.parse(lyrics.lrc?.lyric)
        let translations = Self.parse(lyrics.tlyric?.lyric)
        let romanized = Self.parse(lyrics.romalrc?.lyric)
        let basis = !original.isEmpty ? original : (!translations.isEmpty ? translations : romanized)
        let translationTimes = translations.keys.sorted()
        let romanizationTimes = romanized.keys.sorted()
        cues = basis.sorted { $0.key < $1.key }.map { time, text in
            let translation = Self.match(time, in: translations, keys: translationTimes)
            let romanization = Self.match(time, in: romanized, keys: romanizationTimes)
            return LyricCue(timestamp: time, text: text,
                            translation: translation == text ? nil : translation,
                            romanization: romanization == text ? nil : romanization)
        }
    }

    func pair(at seconds: Double) -> (current: LyricCue?, next: LyricCue?) {
        guard seconds.isFinite, abs(seconds) < Double(Int.max / 2_000) else { return (nil, cues.first) }
        let time = Int((seconds * 1_000).rounded(.down))
        let next = Self.partitionIndex(count: cues.count) { cues[$0].timestamp > time }
        return (next > 0 ? cues[next - 1] : nil, cues[next...].first(where: { !$0.text.isEmpty }))
    }

    private static func parse(_ source: String?) -> [Int: String] {
        guard let source else { return [:] }
        let whole = NSRange(source.startIndex..., in: source)
        let milliseconds: Int
        if let offsetMatch = offset.firstMatch(in: source, range: whole),
           let range = Range(offsetMatch.range(at: 1), in: source) {
            milliseconds = Int(source[range]) ?? 0
        } else {
            milliseconds = 0
        }
        var output: [Int: String] = [:]
        for raw in source.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            let matches = timestamp.matches(in: line, range: NSRange(line.startIndex..., in: line))
            guard let last = matches.last, let lastRange = Range(last.range, in: line) else { continue }
            let text = line[lastRange.upperBound...].trimmingCharacters(in: .whitespaces)
            for match in matches {
                guard let minutesRange = Range(match.range(at: 1), in: line),
                      let secondsRange = Range(match.range(at: 2), in: line),
                      let minutes = Int(line[minutesRange]), minutes < 1_000_000,
                      let seconds = Int(line[secondsRange]), seconds < 60 else { continue }
                var fraction = 0
                if let range = Range(match.range(at: 3), in: line) {
                    let field = line[range]
                    fraction = (Int(field) ?? 0) * (field.count == 1 ? 100 : (field.count == 2 ? 10 : 1))
                }
                let base = (minutes * 60 + seconds) * 1_000 + fraction
                // LRC 的正 offset 表示提前显示。
                let (adjusted, overflow) = base.subtractingReportingOverflow(milliseconds)
                guard !overflow, abs(Double(adjusted)) < Double(Int.max / 2) else { continue }
                let key = max(0, adjusted)
                if let previous = output[key], !previous.isEmpty {
                    if !text.isEmpty, previous != text { output[key] = previous + " / " + text }
                } else {
                    output[key] = text
                }
            }
        }
        return output
    }

    private static func match(_ time: Int, in entries: [Int: String], keys: [Int]) -> String? {
        if let exact = entries[time], !exact.isEmpty { return exact }
        let index = partitionIndex(count: keys.count) { keys[$0] >= time }
        let candidates = [index - 1, index].filter { keys.indices.contains($0) }
        guard let closest = candidates.map({ keys[$0] }).min(by: { abs($0 - time) < abs($1 - time) }),
              abs(closest - time) <= 180, let text = entries[closest], !text.isEmpty else { return nil }
        return text
    }

    private static func partitionIndex(count: Int, where predicate: (Int) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = low + (high - low) / 2
            if predicate(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

@MainActor
final class LyricSyncController: ObservableObject {
    @Published private(set) var current: LyricCue?
    @Published private(set) var next: LyricCue?
    @Published private(set) var cues: [LyricCue] = []
    @Published private(set) var message: String?
    var onLineChange: (() -> Void)?

    private let api: NeteaseAPIClient
    private var trackID: Int64?
    private var timeline: LyricTimeline?
    private var pending: Task<Void, Never>?
    private var playing = false
    private var exhausted = false
    private var time: Double = 0
    private var retryAfter: Date?

    init(api: NeteaseAPIClient) { self.api = api }

    func configure(trackID: Int64?, playing: Bool, time: Double) {
        if self.trackID != trackID {
            cancelFetch()
            self.trackID = trackID
            timeline = nil
            cues = []
            message = nil
            exhausted = false
            retryAfter = nil
            current = nil
            next = nil
        }
        self.playing = playing
        self.time = time
        if playing {
            sync(to: time)
            loadIfNeeded()
        } else {
            cancelFetch()
        }
    }

    func sync(to seconds: Double) {
        time = seconds
        guard playing, let timeline else { return }
        let pair = timeline.pair(at: seconds)
        guard pair.current != current || pair.next != next else { return }
        current = pair.current
        next = pair.next
        onLineChange?()
    }

    private func loadIfNeeded() {
        guard let trackID, timeline == nil, pending == nil, !exhausted else { return }
        pending = Task { [weak self, api] in
            for attempt in 0..<2 {
                guard let self, self.playing, !Task.isCancelled else { return }
                do {
                    // LRC 每首歌读取一次。250 ms 时间观察只在本地查找歌词行。
                    if let retry = self.retryAfter, retry > Date() {
                        let remaining = retry.timeIntervalSinceNow
                        if remaining > 0 { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
                    }
                    try Task.checkCancellation()
                    let lyrics = try await api.lyrics(trackID: trackID)
                    try Task.checkCancellation()
                    let timeline = LyricTimeline(lyrics)
                    self.timeline = timeline
                    self.cues = timeline.cues
                    self.message = timeline.cues.isEmpty ? "这首歌暂无时间轴歌词。" : nil
                    self.pending = nil
                    self.sync(to: self.time)
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    switch error as? NeteaseError {
                    case .signInRequired?, .riskControl?:
                        self.exhausted = true
                        self.message = error.localizedDescription
                        self.pending = nil
                        return
                    default: break
                    }
                    self.retryAfter = Date().addingTimeInterval(2)
                    if attempt == 1 {
                        self.exhausted = true
                        self.message = "暂时无法获取歌词。"
                    }
                }
            }
            if !Task.isCancelled { self?.pending = nil }
        }
    }

    private func cancelFetch() {
        pending?.cancel()
        pending = nil
    }
}
