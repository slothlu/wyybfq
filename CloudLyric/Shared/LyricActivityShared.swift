import ActivityKit
import Foundation

// 这个物理文件必须同时加入主 App 和 Widget Extension 的 Compile Sources。
// 类型名以及动态状态的字段、类型和编码结构在两个 target 中必须完全一致。
@available(iOS 16.1, *)
struct LyricActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let currentLine: String
        let nextLine: String
        let isPlaying: Bool
        let progress: Double
    }

    let song: String
    let artist: String
    let coverHue: Double

    static func boundedText(_ text: String, bytes: Int) -> String {
        let singleLine = String(text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) ? " " : String(scalar)
        }.joined()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.utf8.count > bytes else { return singleLine }
        var bounded = ""
        var remaining = bytes - "…".utf8.count
        for character in singleLine {
            let length = String(character).utf8.count
            guard length <= remaining else { break }
            bounded.append(character)
            remaining -= length
        }
        return bounded + "…"
    }
}
