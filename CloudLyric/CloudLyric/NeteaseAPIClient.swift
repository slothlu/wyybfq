import Foundation
import Security

enum QRLoginPath: String, CaseIterable, Identifiable {
    case plain, encrypted
    var id: String { rawValue }
    var title: String { self == .plain ? "路径 A · 裸表单" : "路径 B · eapi" }
    static let preference = "qrLoginPath"
}

enum AudioQuality: String, CaseIterable, Identifiable {
    case standard, higher, exhigh, lossless, hires
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: return "标准"
        case .higher: return "较高"
        case .exhigh: return "极高"
        case .lossless: return "无损"
        case .hires: return "Hi-Res"
        }
    }
    var fallbackOrder: [AudioQuality] {
        let lower = Self.allCases.prefix { $0 != self }
        return [self] + Array(lower.reversed())
    }
}

struct NeteaseTrack: Decodable, Identifiable, Equatable {
    struct Artist: Decodable, Equatable { let name: String }
    let id: Int64
    let name: String
    private let ar: [Artist]?
    private let artists: [Artist]?
    private let dt: Double?
    private let duration: Double?

    var artistName: String {
        let names = (ar ?? artists ?? []).map(\.name).joined(separator: " / ")
        return names.isEmpty ? "未知艺术家" : names
    }
    var durationSeconds: Double { max(0, (dt ?? duration ?? 0) / 1_000) }
    // 本地封面使用稳定配色，无需额外访问图片服务。
    var coverHue: Double { Double(id.magnitude % 360) / 360 }
}

struct NeteasePlaylist: Decodable, Identifiable {
    let id: Int64
    let name: String
    let trackCount: Int?
}

struct NeteaseAccount: Equatable {
    let id: Int64
    let nickname: String
}

struct NeteaseLyrics: Decodable {
    struct Document: Decodable { let lyric: String? }
    let lrc: Document?
    let tlyric: Document?
    let romalrc: Document?
}

struct NeteaseStream {
    let url: URL
    let quality: AudioQuality
}

enum NeteaseError: LocalizedError {
    case signInRequired, riskControl, unavailable, malformedResponse, missingCookie, invalidKeychain(OSStatus)
    case invalidKeyFormat, invalidProvidedKey
    case http(Int), server(Int)

    var errorDescription: String? {
        switch self {
        case .signInRequired: return "登录已失效，请重新扫码。"
        case .riskControl: return "网易云音乐触发了风控（8821）。请稍后再试。"
        case .unavailable: return "当前账号没有可用的播放地址。"
        case .malformedResponse: return "服务器返回的数据格式有误。"
        case .missingCookie: return "扫码已确认，服务端未返回有效的 MUSIC_U。请重新扫码。"
        case .invalidKeyFormat: return "请输入有效的 MUSIC_U 值或 MUSIC_U=…，请勿包含换行。"
        case .invalidProvidedKey: return "网易云未认可这条 MUSIC_U，请检查凭据是否已过期。"
        case .invalidKeychain: return "无法访问本机钥匙串。请解锁设备后重试。"
        case .http(let code): return "网易云接口返回 HTTP \(code)。"
        case .server(let code): return "网易云音乐请求失败（\(code)）。"
        }
    }
}

extension Notification.Name {
    static let neteaseSessionExpired = Notification.Name("neteaseSessionExpired")
}

actor NeteaseAPIClient {
    enum Transport: Equatable { case form, weapi, eapi }

    struct Credential: Codable, Equatable {
        let token: String
        let expires: Date?
        let csrf: String?
        var isValid: Bool { !token.isEmpty && (expires.map { $0 > Date() } ?? true) }

        static func fromKey(_ input: String) throws -> Credential {
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.contains(where: \.isNewline) else { throw NeteaseError.invalidKeyFormat }
            let pairs = text.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            func value(_ name: String) -> String? {
                let prefix = name + "="
                return pairs.first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) }
            }
            let token = value("MUSIC_U") ?? text
            guard isCookieValue(token) else { throw NeteaseError.invalidKeyFormat }
            let csrf = value("__csrf").flatMap { isCookieValue($0) ? $0 : nil }
            return Credential(token: token, expires: nil, csrf: csrf)
        }

        private static func isCookieValue(_ text: String) -> Bool {
            // 仅允许 Cookie 值中的 ASCII 字节，避免把分隔符或控制字符带入请求头。
            !text.isEmpty && text.utf8.count <= 4096 && text.utf8.allSatisfy { byte in
                switch byte {
                case 0x21, 0x23...0x2B, 0x2D...0x3A, 0x3C...0x5B, 0x5D...0x7E: return true
                default: return false
                }
            }
        }

        static func read(from response: HTTPURLResponse, url: URL, previous: Credential?) -> Credential? {
            guard let raw = response.value(forHTTPHeaderField: "Set-Cookie") else { return nil }
            // HTTPURLResponse 可能折叠多条 Set-Cookie。只从下一个 cookie-name= 前拆开，保留 Expires 中的逗号。
            let entries = raw.replacingOccurrences(of: #",(?=\s*[A-Za-z0-9_!#$%&'*+.^|~-]+=)"#,
                                                  with: "\n", options: .regularExpression)
                .split(whereSeparator: \.isNewline)
            let cookies = entries.flatMap {
                HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": $0.trimmingCharacters(in: .whitespaces)], for: url)
            }
            guard let music = cookies.first(where: { $0.name == "MUSIC_U" }) else { return nil }
            let csrf = cookies.first(where: { $0.name == "__csrf" })?.value ?? previous?.csrf
            return Credential(token: music.value, expires: music.expiresDate, csrf: csrf)
        }
    }

    private struct Envelope: Decodable { let code: Int }
    private struct QRReply: Decodable {
        struct Payload: Decodable { let unikey: String? }
        let code: Int
        let unikey: String?

        enum CodingKeys: String, CodingKey { case code, unikey, data }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if let number = try? values.decode(Int.self, forKey: .code) {
                code = number
            } else if let text = try? values.decode(String.self, forKey: .code), let number = Int(text) {
                code = number
            } else {
                throw NeteaseError.malformedResponse
            }
            let direct = try? values.decode(String.self, forKey: .unikey)
            let nested = (try? values.decode(Payload.self, forKey: .data))?.unikey
            unikey = [direct, nested].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
        }
    }

    private struct AccountReply: Decodable {
        struct Account: Decodable { let id: Int64 }
        struct Profile: Decodable { let userId: Int64; let nickname: String? }
        let account: Account?
        let profile: Profile?

        var user: NeteaseAccount? {
            if let profile, profile.userId > 0 { return .init(id: profile.userId, nickname: profile.nickname ?? "网易云音乐用户") }
            if let account, account.id > 0 { return .init(id: account.id, nickname: "网易云音乐用户") }
            return nil
        }
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            let url = request.url
            completionHandler(url?.scheme == "https" && url?.host == task.originalRequest?.url?.host ? request : nil)
        }
    }

    private let session: URLSession
    private var deviceId: String?
    private var credential: Credential?
    private var loadedCredential = false
    // 世代号隔离退出/换号之前已发出的请求及刷新响应。
    private var generation = 0
    private var lastRefresh: Date?
    private var refreshing = false
    private static let userAgent = "NeteaseMusicDesktop/3.0.18"
    private static let apiHost = "interface.music.163.com"
    private static let webHost = "music.163.com"

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 18
        session = URLSession(configuration: config, delegate: RedirectPolicy(), delegateQueue: nil)
    }

    func hasCredential() throws -> Bool {
        if !loadedCredential {
            credential = try CookieKeychain.load()
            loadedCredential = true
        }
        guard let credential else { return false }
        guard credential.isValid else {
            try clearCredential(expired: true)
            return false
        }
        return true
    }

    func commitCredential(_ proposed: Credential) throws {
        try Task.checkCancellation()
        guard proposed.isValid else { throw NeteaseError.missingCookie }
        try CookieKeychain.save(proposed)
        generation += 1
        credential = proposed
        loadedCredential = true
        lastRefresh = nil
    }

    func signOut() throws { try clearCredential(expired: false) }

    func signInWithKey(_ input: String) async throws -> NeteaseAccount {
        let supplied = try Credential.fromKey(input)
        let version = generation
        let response: (Data, HTTPURLResponse, URL)
        do {
            // 仅用这次输入验证账号，验证成功前不写入钥匙串或更换现有会话。
            response = try await send("/api/nuser/account/get", fields: [:], transport: .eapi,
                                      authenticated: false, credentialOverride: supplied)
        } catch NeteaseError.http(401) {
            throw NeteaseError.invalidProvidedKey
        }
        try Task.checkCancellation()
        guard version == generation else { throw CancellationError() }
        let (data, http, url) = response
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw NeteaseError.malformedResponse
        }
        if [301, 401, -101].contains(envelope.code) { throw NeteaseError.invalidProvidedKey }
        try validate(code: envelope.code, authenticated: false)
        guard let reply = try? JSONDecoder().decode(AccountReply.self, from: data) else {
            throw NeteaseError.malformedResponse
        }
        let confirmed = Credential.read(from: http, url: url, previous: supplied) ?? supplied
        guard let profile = reply.profile, profile.userId > 0, let user = reply.user, confirmed.isValid else {
            throw NeteaseError.invalidProvidedKey
        }
        try commitCredential(confirmed)
        return user
    }

    func qrKey(path: QRLoginPath) async throws -> String {
        let (data, _, _) = try await send("/api/login/qrcode/unikey", fields: ["type": 3],
                                          transport: path == .plain ? .form : .eapi,
                                          authenticated: false, host: Self.apiHost)
        guard let reply = try? JSONDecoder().decode(QRReply.self, from: data) else {
            throw NeteaseError.malformedResponse
        }
        try validate(code: reply.code, authenticated: false)
        guard let key = reply.unikey else { throw NeteaseError.malformedResponse }
        return key
    }

    func qrStatus(key: String, path: QRLoginPath) async throws -> (Int, Credential?) {
        let (data, response, url) = try await send("/api/login/qrcode/client/login",
                                                 fields: ["type": 3, "key": key],
                                                 transport: path == .plain ? .form : .eapi,
                                                 authenticated: false, host: Self.apiHost)
        guard let code = (try? JSONDecoder().decode(QRReply.self, from: data))?.code else {
            throw NeteaseError.malformedResponse
        }
        // 只有 803 表示用户已在官方 App 确认。此时才接受 Set-Cookie 中的 MUSIC_U。
        let authorized = code == 803 ? Credential.read(from: response, url: url, previous: nil) : nil
        return (code, authorized)
    }

    func account() async throws -> NeteaseAccount {
        let reply: AccountReply = try await request("/api/nuser/account/get", transport: .eapi)
        if let user = reply.user { return user }
        try clearCredential(expired: true)
        throw NeteaseError.signInRequired
    }

    func refreshIfNeeded() async throws {
        guard try hasCredential(), !refreshing, let credential else { return }
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < 6 * 3_600 { return }
        if let expires = credential.expires, expires.timeIntervalSinceNow > 7 * 86_400 { return }
        refreshing = true
        defer { refreshing = false }
        let _: Envelope = try await request("/api/login/token/refresh", transport: .weapi)
        lastRefresh = Date()
    }

    func playlists(userID: Int64) async throws -> [NeteasePlaylist] {
        struct Reply: Decodable { let playlist: [NeteasePlaylist]; let more: Bool? }
        var result: [NeteasePlaylist] = []
        var offset = 0
        while true {
            let reply: Reply = try await request("/api/user/playlist",
                                                 ["uid": userID, "limit": 100, "offset": offset], transport: .weapi)
            result.append(contentsOf: reply.playlist)
            guard reply.more == true, !reply.playlist.isEmpty else { return result }
            offset += reply.playlist.count
        }
    }

    func tracks(playlistID: Int64) async throws -> [NeteaseTrack] {
        struct TrackID: Decodable { let id: Int64 }
        struct Playlist: Decodable { let trackIds: [TrackID]?; let tracks: [NeteaseTrack]? }
        struct Reply: Decodable { let playlist: Playlist }
        struct Songs: Decodable { let songs: [NeteaseTrack] }
        let reply: Reply = try await request("/api/v3/playlist/detail", ["id": playlistID, "n": 100], transport: .weapi)
        guard let ids = reply.playlist.trackIds?.map(\.id), !ids.isEmpty else { return reply.playlist.tracks ?? [] }
        var tracks: [NeteaseTrack] = []
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = ids[start..<min(start + 200, ids.count)]
            let encoded = try JSONEncoder().encode(batch.map { ["id": $0] })
            let details: Songs = try await request("/api/v3/song/detail",
                                                   ["c": String(decoding: encoded, as: UTF8.self)], transport: .weapi)
            let byID = Dictionary(details.songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            tracks.append(contentsOf: batch.compactMap { byID[$0] })
        }
        return tracks
    }

    func dailyRecommendations() async throws -> [NeteaseTrack] {
        struct Payload: Decodable { let dailySongs: [NeteaseTrack]? }
        struct Reply: Decodable { let data: Payload?; let recommend: [NeteaseTrack]? }
        let reply: Reply = try await request("/api/v3/discovery/recommend/songs", transport: .eapi)
        return reply.data?.dailySongs ?? reply.recommend ?? []
    }

    func search(_ query: String) async throws -> [NeteaseTrack] {
        struct Result: Decodable { let songs: [NeteaseTrack]? }
        struct Reply: Decodable { let result: Result? }
        let reply: Reply = try await request("/api/cloudsearch/pc",
                                             ["s": query, "type": 1, "limit": 50, "offset": 0], transport: .eapi)
        return reply.result?.songs ?? []
    }

    func lyrics(trackID: Int64) async throws -> NeteaseLyrics {
        try await request("/api/song/lyric", ["id": trackID, "lv": -1, "kv": -1, "tv": -1, "rv": -1], transport: .form)
    }

    func stream(trackID: Int64, preferred: AudioQuality) async throws -> NeteaseStream {
        struct Audio: Decodable { let url: String?; let level: String?; let freeTrialInfo: Trial? }
        struct Trial: Decodable { let start: Double?; let end: Double? }
        struct Reply: Decodable { let data: [Audio]? }
        for quality in preferred.fallbackOrder {
            try Task.checkCancellation()
            let reply: Reply = try await request("/api/song/enhance/player/url/v1",
                                                 ["ids": "[\(trackID)]", "level": quality.rawValue, "encodeType": "flac"],
                                                 transport: .eapi)
            guard let audio = reply.data?.first, audio.freeTrialInfo == nil,
                  let rawURL = audio.url, var parts = URLComponents(string: rawURL),
                  let host = parts.host?.lowercased(),
                  host == Self.webHost || host.hasSuffix(".music.163.com") || host.hasSuffix(".music.126.net"),
                  parts.user == nil, parts.password == nil,
                  parts.scheme == "https" || parts.scheme == "http" else { continue }
            // 音频直接请求网易云自有 CDN，保留返回地址的路径和签名参数。
            parts.scheme = "https"
            if let url = parts.url {
                return NeteaseStream(url: url, quality: audio.level.flatMap(AudioQuality.init(rawValue:)) ?? quality)
            }
        }
        throw NeteaseError.unavailable
    }

    private func request<T: Decodable>(_ path: String, _ fields: [String: Any] = [:],
                                        transport: Transport) async throws -> T {
        guard try hasCredential() else { throw NeteaseError.signInRequired }
        let version = generation
        let sentToken = credential?.token
        let (data, response, url) = try await send(path, fields: fields, transport: transport, authenticated: true)
        guard version == generation else { throw CancellationError() }
        let isCurrentToken = sentToken == credential?.token
        try validate(code: JSONDecoder().decode(Envelope.self, from: data).code, authenticated: isCurrentToken)
        if isCurrentToken, let updated = Credential.read(from: response, url: url, previous: credential) {
            guard updated.isValid else {
                try clearCredential(expired: true)
                throw NeteaseError.signInRequired
            }
            if updated != credential {
                try CookieKeychain.save(updated)
                credential = updated
            }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func send(_ path: String, fields: [String: Any], transport: Transport,
                      authenticated: Bool, host: String? = nil,
                      credentialOverride: Credential? = nil) async throws -> (Data, HTTPURLResponse, URL) {
        try Task.checkCancellation()
        if authenticated, try !hasCredential() { throw NeteaseError.signInRequired }
        let version = generation
        let cookie = credentialOverride ?? (authenticated ? credential : nil)
        let timestamp = String(Int64(Date().timeIntervalSince1970 * 1_000))
        let prefix = transport == .eapi ? "/eapi" : (transport == .weapi ? "/weapi" : "/api")
        var target = URLComponents()
        target.scheme = "https"
        target.host = host ?? (transport == .eapi ? Self.apiHost : Self.webHost)
        target.path = prefix + String(path.dropFirst(4))
        // 每个 API URL 带毫秒时间戳，避免二维码状态和短时播放地址被缓存。
        target.queryItems = [URLQueryItem(name: "timestamp", value: timestamp)]
        if transport == .weapi, let csrf = cookie?.csrf {
            target.queryItems?.append(URLQueryItem(name: "csrf_token", value: csrf))
        }
        guard let url = target.url else { throw NeteaseError.malformedResponse }

        var payload = fields
        var headers = ["os": "osx", "appver": "3.0.18"]
        if transport == .eapi {
            let identifier = try deviceId ?? CookieKeychain.deviceID()
            deviceId = identifier
            headers["deviceId"] = identifier
        }
        if let cookie { headers["MUSIC_U"] = cookie.token }
        if let csrf = cookie?.csrf { headers["__csrf"] = csrf }
        let form: [String: String]
        switch transport {
        case .form:
            form = fields.mapValues { String(describing: $0) }
        case .weapi:
            payload["csrf_token"] = cookie?.csrf ?? ""
            form = try NeteaseCrypto.weapiEncrypt(json: JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        case .eapi:
            var fingerprint = headers
            fingerprint["requestId"] = timestamp + String(format: "%04d", Int.random(in: 0...9_999))
            fingerprint["osver"] = "Version 14.0"
            payload["header"] = fingerprint
            form = try NeteaseCrypto.eapiEncrypt(path: path, json: JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if transport == .eapi {
            for name in ["os", "appver", "deviceId"] { request.setValue(headers[name], forHTTPHeaderField: name) }
        }
        if cookie != nil || transport == .eapi {
            let fields = headers.filter { transport == .eapi || $0.key == "MUSIC_U" || $0.key == "__csrf" }
            request.setValue(fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "),
                             forHTTPHeaderField: "Cookie")
        }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let body = form.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")"
        }.joined(separator: "&")
        request.httpBody = Data(body.utf8)

        let (data, rawResponse) = try await session.data(for: request)
        try Task.checkCancellation()
        guard !authenticated || version == generation else { throw CancellationError() }
        guard let response = rawResponse as? HTTPURLResponse else { throw NeteaseError.malformedResponse }
        if (try? JSONDecoder().decode(Envelope.self, from: data))?.code == 8821 { throw NeteaseError.riskControl }
        guard (200..<300).contains(response.statusCode) else {
            if authenticated, cookie?.token == credential?.token, [301, 401].contains(response.statusCode) {
                try validate(code: response.statusCode, authenticated: true)
            }
            throw NeteaseError.http(response.statusCode)
        }
        return (data, response, response.url ?? url)
    }

    private func validate(code: Int, authenticated: Bool) throws {
        guard code != 200 else { return }
        // 8821 是服务端风控，结束流程并向 UI 报告，等待用户主动重试。
        if code == 8821 { throw NeteaseError.riskControl }
        if authenticated, [301, 401, -101].contains(code) {
            try clearCredential(expired: true)
            throw NeteaseError.signInRequired
        }
        throw NeteaseError.server(code)
    }

    private func clearCredential(expired: Bool) throws {
        try CookieKeychain.delete()
        generation += 1
        credential = nil
        loadedCredential = true
        lastRefresh = nil
        if expired { NotificationCenter.default.post(name: .neteaseSessionExpired, object: nil) }
    }
}

private enum CookieKeychain {
    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "CloudLyric") + ".netease",
            kSecAttrAccount as String: account
        ]
    }

    static func load() throws -> NeteaseAPIClient.Credential? {
        guard let data = try loadData(account: "MUSIC_U") else { return nil }
        return try JSONDecoder().decode(NeteaseAPIClient.Credential.self, from: data)
    }

    static func deviceID() throws -> String {
        if let data = try loadData(account: "deviceId"), let existing = String(data: data, encoding: .utf8), !existing.isEmpty {
            return existing
        }
        let newID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try saveData(Data(newID.utf8), account: "deviceId")
        return newID
    }

    private static func loadData(account: String) throws -> Data? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw NeteaseError.invalidKeychain(status) }
        return data
    }

    static func save(_ credential: NeteaseAPIClient.Credential) throws {
        try saveData(JSONEncoder().encode(credential), account: "MUSIC_U")
    }

    private static func saveData(_ data: Data, account: String) throws {
        let key = query(account)
        let values = [kSecValueData as String: data]
        var status = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var record = key
            record[kSecValueData as String] = data
            record[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NeteaseError.invalidKeychain(status) }
    }

    static func delete() throws {
        let status = SecItemDelete(query("MUSIC_U") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NeteaseError.invalidKeychain(status) }
    }
}
