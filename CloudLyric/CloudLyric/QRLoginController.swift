import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

@MainActor
final class QRLoginController: ObservableObject {
    @Published private(set) var account: NeteaseAccount?
    @Published private(set) var qrImage: CGImage?
    @Published private(set) var status = "使用网易云音乐 App 扫码登录"
    @Published private(set) var keyLoginError: String?
    @Published private var work: Work = .idle

    var isBusy: Bool { work != .idle }
    var isRequestingCode: Bool { work == .requestingCode }
    var isSigningInWithKey: Bool { work == .keySignIn }

    private enum Work: Equatable { case idle, restore, requestingCode, polling, keySignIn, signOut }

    private let api: NeteaseAPIClient
    private let context = CIContext()
    private var pending: Task<Void, Never>?
    private var key: String?
    private var deadline: Date?
    private var foreground: Bool?
    private var path: QRLoginPath = .plain

    init(api: NeteaseAPIClient) { self.api = api }

    func setForeground(_ active: Bool) {
        guard foreground != active else { return }
        foreground = active
        guard active else {
            if isRequestingCode { status = "二维码请求已暂停，请重新获取。" }
            if isSigningInWithKey { keyLoginError = "Key 验证已暂停，请重试。" }
            cancelWork()
            return
        }
        guard let key, let deadline else {
            if work == .idle { restore() }
            return
        }
        if deadline > Date() {
            launch(.polling) { await $0.poll(key: key, until: deadline, path: $0.path) }
        } else {
            expireQR()
        }
    }

    func newCode(using path: QRLoginPath) {
        guard account == nil, !isSigningInWithKey else { return }
        // 可交互的登录页收到点击就开始请求，避免场景状态短暂 inactive 时忽略操作。
        foreground = true
        self.path = path
        clearQR()
        status = "正在获取二维码…"
        launch(.requestingCode) {
            do {
                let key = try await $0.api.qrKey(path: path)
                try Task.checkCancellation()
                guard let image = $0.makeQR(key) else {
                    $0.status = "已获取二维码密钥，但设备无法生成二维码图像。请重试。"
                    return
                }
                let deadline = Date().addingTimeInterval(180)
                $0.key = key
                $0.deadline = deadline
                $0.qrImage = image
                $0.status = "请用网易云音乐 App 扫码"
                $0.work = .polling
                try await Task.sleep(nanoseconds: 2_000_000_000)
                await $0.poll(key: key, until: deadline, path: path)
            } catch {
                guard !Task.isCancelled else { return }
                $0.status = "获取二维码失败 · " + Self.describe(error)
            }
        }
    }

    func beginKeyLogin() { keyLoginError = nil }

    func signInWithKey(_ input: String) {
        guard account == nil, !isSigningInWithKey else { return }
        foreground = true
        keyLoginError = nil
        clearQR()
        status = "正在验证登录凭据…"
        launch(.keySignIn) {
            do {
                let account = try await $0.api.signInWithKey(input)
                try Task.checkCancellation()
                $0.account = account
                $0.status = "已登录"
            } catch {
                guard !Task.isCancelled else { return }
                $0.keyLoginError = Self.describe(error)
                $0.status = "Key 登录未完成，请重试或使用扫码登录。"
            }
        }
    }

    func cancelKeyLogin() {
        guard isSigningInWithKey else { return }
        cancelWork()
        status = "使用网易云音乐 App 扫码登录"
    }

    func signOut() {
        launch(.signOut) {
            do {
                try await $0.api.signOut()
                $0.sessionExpired(message: "已退出登录")
            } catch {
                guard !Task.isCancelled else { return }
                $0.status = error.localizedDescription
            }
        }
    }

    func sessionExpired(message: String = "登录已失效，请重新扫码。") {
        // 自动恢复报告旧会话过期时，保留正在发起的新登录。
        if account == nil, isRequestingCode || isSigningInWithKey || qrImage != nil { return }
        account = nil
        clearQR()
        status = message
    }

    func restore() {
        launch(.restore) { controller in
            do {
                guard try await controller.api.hasCredential() else { return }
                let account = try await controller.api.account()
                try Task.checkCancellation()
                controller.account = account
                controller.status = "已登录"
                try await controller.api.refreshIfNeeded()
            } catch {
                guard !Task.isCancelled else { return }
                controller.status = Self.describe(error)
            }
        }
    }

    private func poll(key: String, until deadline: Date, path: QRLoginPath) async {
        defer { if !Task.isCancelled { clearQR() } }
        while !Task.isCancelled, foreground == true, Date() < deadline {
            do {
                let (code, credential) = try await api.qrStatus(key: key, path: path)
                try Task.checkCancellation()
                switch code {
                case 800:
                    expireQR()
                    return
                case 801: status = "等待扫码"
                case 802: status = "已扫码，请在网易云音乐 App 中确认"
                case 803:
                    clearQR()
                    work = .restore
                    status = "已确认扫码，正在验证账号…"
                    guard let credential else { throw NeteaseError.missingCookie }
                    try await api.commitCredential(credential)
                    let user = try await api.account()
                    try Task.checkCancellation()
                    account = user
                    status = "已登录"
                    try await api.refreshIfNeeded()
                    return
                case 8821:
                    // 风控时终止扫码任务，等待用户主动发起下一次扫码。
                    throw NeteaseError.riskControl
                default: throw NeteaseError.server(code)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if self.key != nil, Self.isRetryable(error) {
                    status = "二维码已生成，正在重试确认状态 · " + Self.describe(error)
                } else {
                    status = "扫码登录失败 · " + Self.describe(error)
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        if !Task.isCancelled { expireQR() }
    }

    private func clearQR() {
        key = nil
        deadline = nil
        qrImage = nil
    }

    private func expireQR() {
        clearQR()
        status = "二维码已过期，请重新获取。"
    }

    private func launch(_ work: Work, _ operation: @escaping @MainActor (QRLoginController) async -> Void) {
        cancelWork()
        self.work = work
        pending = Task { [weak self] in
            guard let self else { return }
            await operation(self)
            if !Task.isCancelled {
                self.work = .idle
                self.pending = nil
            }
        }
    }

    private func cancelWork() {
        pending?.cancel()
        pending = nil
        work = .idle
    }

    private func makeQR(_ key: String) -> CGImage? {
        var address = URLComponents()
        address.scheme = "https"
        address.host = "music.163.com"
        address.path = "/login"
        address.queryItems = [URLQueryItem(name: "codekey", value: key)]
        guard let url = address.url else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let symbol = filter.outputImage else { return nil }
        let enlarged = symbol.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return context.createCGImage(enlarged, from: enlarged.extent)
    }

    private static func isRetryable(_ error: Error) -> Bool {
        if let apiError = error as? NeteaseError, case .http(let status) = apiError {
            return (500...599).contains(status)
        }
        guard let network = error as? URLError else { return false }
        return [.timedOut, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
                .networkConnectionLost, .notConnectedToInternet].contains(network.code)
    }

    private static func describe(_ error: Error) -> String {
        guard let network = error as? URLError else { return error.localizedDescription }
        let detail: String
        switch network.code {
        case .timedOut: detail = "网易云接口响应超时"
        case .cannotFindHost, .dnsLookupFailed: detail = "无法解析网易云接口域名"
        case .cannotConnectToHost, .networkConnectionLost: detail = "与网易云的连接未建立或已中断"
        case .notConnectedToInternet: detail = "设备当前无法访问网络"
        case .secureConnectionFailed, .serverCertificateUntrusted: detail = "与网易云的 HTTPS 连接未通过验证"
        default: detail = "访问网易云接口时发生网络错误"
        }
        return "\(detail)（\(network.code.rawValue)）。"
    }
}
