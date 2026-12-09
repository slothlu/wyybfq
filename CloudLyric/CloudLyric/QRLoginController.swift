import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

@MainActor
final class QRLoginController: ObservableObject {
    @Published private(set) var account: NeteaseAccount?
    @Published private(set) var qrImage: CGImage?
    @Published private(set) var status = "使用网易云音乐 App 扫码登录"
    @Published private(set) var isBusy = false
    @Published private(set) var restoring = false

    private let api: NeteaseAPIClient
    private let context = CIContext()
    private var pending: Task<Void, Never>?
    private var key: String?
    private var deadline: Date?
    private var foreground = false
    private var path: QRLoginPath = .plain

    init(api: NeteaseAPIClient) { self.api = api }

    func setForeground(_ active: Bool) {
        foreground = active
        guard active else {
            cancelWork()
            return
        }
        guard let key, let deadline else {
            restore()
            return
        }
        if deadline > Date() {
            launch { await $0.poll(key: key, until: deadline, path: $0.path) }
        } else {
            expireQR()
        }
    }

    func newCode(using path: QRLoginPath) {
        guard foreground, account == nil else { return }
        self.path = path
        key = nil
        deadline = nil
        qrImage = nil
        launch {
            $0.status = "正在获取二维码…"
            do {
                let key = try await $0.api.qrKey(path: path)
                try Task.checkCancellation()
                guard let image = $0.makeQR(key) else { throw NeteaseError.malformedResponse }
                let deadline = Date().addingTimeInterval(180)
                $0.key = key
                $0.deadline = deadline
                $0.qrImage = image
                $0.status = "请用网易云音乐 App 扫码"
                await $0.poll(key: key, until: deadline, path: path)
            } catch {
                guard !Task.isCancelled else { return }
                $0.status = error.localizedDescription
            }
        }
    }

    func signOut() {
        launch {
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
        account = nil
        key = nil
        deadline = nil
        qrImage = nil
        status = message
    }

    func restore() {
        launch { controller in
            controller.restoring = controller.account == nil
            defer { if !Task.isCancelled { controller.restoring = false } }
            do {
                guard try await controller.api.hasCredential() else { return }
                let account = try await controller.api.account()
                try Task.checkCancellation()
                controller.account = account
                try await controller.api.refreshIfNeeded()
            } catch {
                guard !Task.isCancelled else { return }
                controller.status = error.localizedDescription
            }
        }
    }

    private func poll(key: String, until deadline: Date, path: QRLoginPath) async {
        defer {
            if !Task.isCancelled {
                self.key = nil
                self.deadline = nil
                qrImage = nil
            }
        }
        while !Task.isCancelled, foreground, Date() < deadline {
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
                    self.key = nil
                    self.deadline = nil
                    qrImage = nil
                    guard let credential else { throw NeteaseError.missingCookie }
                    try await api.commitQR(credential)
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
            } catch is URLError where !Task.isCancelled && self.key != nil {
                status = "网络连接暂不可用，正在等待重试…"
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        if !Task.isCancelled { expireQR() }
    }

    private func expireQR() {
        key = nil
        deadline = nil
        qrImage = nil
        status = "二维码已过期，请重新获取。"
    }

    private func launch(_ operation: @escaping @MainActor (QRLoginController) async -> Void) {
        cancelWork()
        isBusy = true
        pending = Task { [weak self] in
            guard let self else { return }
            await operation(self)
            if !Task.isCancelled { isBusy = false }
        }
    }

    private func cancelWork() {
        pending?.cancel()
        pending = nil
        isBusy = false
        restoring = false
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
}
