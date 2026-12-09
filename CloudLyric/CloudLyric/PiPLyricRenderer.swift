import AVKit
import CoreMedia
import CoreVideo
import os
import SwiftUI
import UIKit

@MainActor
final class PiPLyricRenderer: NSObject, ObservableObject {
    @Published private(set) var possible = false
    @Published private(set) var active = false
    @Published private(set) var starting = false
    @Published private(set) var message: String?
    @Published private(set) var hasFrame = false

    let layer = AVSampleBufferDisplayLayer()
    var onPlaybackCommand: ((Bool) -> Void)?
    var onRestoreInterface: (() -> Void)?
    var supported: Bool { controller != nil }

    private struct Frame: Equatable { let text: String; let secondary: String? }
    private var controller: AVPictureInPictureController?
    private var possibleObserver: NSKeyValueObservation?
    private var scheduledFrame: Task<Void, Never>?
    private var latestFrame: Frame?
    private var lastFrame: Frame?
    private var lastEnqueueTime = -Double.infinity
    private var playing = false
    private nonisolated let pausedSnapshot = OSAllocatedUnfairLock(initialState: true)
    private var stopAfterStart = false

    override init() {
        super.init()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor(red: 0.06, green: 0.05, blue: 0.08, alpha: 1).cgColor
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer,
                                                                 playbackDelegate: self)
        let pip = AVPictureInPictureController(contentSource: source)
        pip.delegate = self
        pip.requiresLinearPlayback = true
        pip.canStartPictureInPictureAutomaticallyFromInline = false
        controller = pip
        possibleObserver = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] pip, _ in
            let possible = pip.isPictureInPicturePossible
            Task { @MainActor in self?.possible = possible }
        }
    }

    func setPlaying(_ value: Bool) {
        guard playing != value else { return }
        playing = value
        pausedSnapshot.withLock { $0 = !value }
        controller?.invalidatePlaybackState()
        if !value {
            scheduledFrame?.cancel()
            scheduledFrame = nil
            latestFrame = nil
            // 暂停和缓冲时停止供帧，保留 SwiftUI 源视图与 PiP 最后一帧。
        }
    }

    func present(text: String, secondary: String?) {
        guard controller != nil, playing else { return }
        let desired = Frame(text: text.isEmpty ? "♪" : text, secondary: secondary)
        guard desired != latestFrame else { return }
        latestFrame = desired
        enqueueWhenReady()
    }

    func start(hasActiveAudioSession: Bool) {
        guard let controller, !starting, !active else { return }
        // 仅在用户启动后台音频、AVAudioSession 已激活且 AVPlayer 正在播放时请求 PiP。
        guard playing, hasActiveAudioSession else {
            message = "请先开始播放，再打开桌面歌词。"
            return
        }
        guard hasFrame, controller.isPictureInPicturePossible else {
            message = "画中画尚未就绪，请稍后重试。"
            return
        }
        message = nil
        stopAfterStart = false
        starting = true
        controller.startPictureInPicture()
    }

    func stop() {
        if starting { stopAfterStart = true }
        if active { controller?.stopPictureInPicture() }
    }

    func reset() {
        setPlaying(false)
        stop()
        layer.flushAndRemoveImage()
        lastFrame = nil
        hasFrame = false
        message = nil
    }

    private func enqueueWhenReady(retryBackpressure: Bool = true) {
        guard playing, let latestFrame, latestFrame != lastFrame, scheduledFrame == nil else { return }
        let remaining = 0.2 - (CACurrentMediaTime() - lastEnqueueTime)
        if remaining > 0 {
            // 仅为已发生的换行安排一帧，合并 200 ms 窗口内更新，没有后台循环。
            scheduleFrame(after: remaining, retryBackpressure: retryBackpressure)
            return
        }
        if layer.status == .failed { layer.flush() }
        guard layer.isReadyForMoreMediaData else {
            if retryBackpressure { scheduleFrame(after: 0.2, retryBackpressure: false) }
            return
        }
        guard let sample = Self.render(latestFrame) else { return }
        layer.enqueue(sample)
        lastFrame = latestFrame
        lastEnqueueTime = CACurrentMediaTime()
        if !hasFrame { hasFrame = true }
    }

    private func scheduleFrame(after delay: Double, retryBackpressure: Bool) {
        scheduledFrame = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ceil(delay * 1_000_000_000)))
            guard let self, !Task.isCancelled else { return }
            self.scheduledFrame = nil
            self.enqueueWhenReady(retryBackpressure: retryBackpressure)
        }
    }

    private static func render(_ frame: Frame) -> CMSampleBuffer? {
        let width = 640
        let height = 360
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor(red: 0.06, green: 0.05, blue: 0.08, alpha: 1).setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            let hasSecondary = frame.secondary?.isEmpty == false
            let y: CGFloat = hasSecondary ? 71 : 130
            let primary = frame.text.replacingOccurrences(of: "\n", with: " ") as NSString
            primary.draw(with: CGRect(x: 24, y: y, width: 592, height: 106),
                         options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                         attributes: [.font: UIFont.systemFont(ofSize: 82, weight: .semibold),
                                      .foregroundColor: UIColor.white, .paragraphStyle: paragraph],
                         context: nil)
            if let secondary = frame.secondary, hasSecondary {
                (secondary as NSString).draw(with: CGRect(x: 36, y: 184, width: 568, height: 91),
                                              options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                              attributes: [.font: UIFont.systemFont(ofSize: 37, weight: .medium),
                                                           .foregroundColor: UIColor(white: 0.79, alpha: 1),
                                                           .paragraphStyle: paragraph],
                                              context: nil)
            }
        }
        guard let cgImage = image.cgImage else { return nil }
        var buffer: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, options, &buffer)
                == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        context?.draw(cgImage, in: CGRect(origin: .zero, size: size))
        context?.flush()
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard context != nil else { return nil }

        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                            formatDescriptionOut: &description) == noErr,
              let description else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 5),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                        formatDescription: description, sampleTiming: &timing,
                                                        sampleBufferOut: &sample) == noErr, let sample else { return nil }
        if let array = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           let first = CFArrayGetValueAtIndex(array, 0) {
            let attachment = unsafeBitCast(first, to: CFMutableDictionary.self)
            CFDictionarySetValue(attachment, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

extension PiPLyricRenderer: AVPictureInPictureSampleBufferPlaybackDelegate, AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        pausedSnapshot.withLock { $0 }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        Task { @MainActor [weak self] in self?.onPlaybackCommand?(playing) }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                skipByInterval skipInterval: CMTime, completion completionHandler: @escaping @Sendable () -> Void) {
        completionHandler()
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        starting = false
        active = true
        if stopAfterStart { stop() }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        starting = false
        active = false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        starting = false
        active = false
        message = "画中画启动失败：\(error.localizedDescription)"
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        onRestoreInterface?()
        completionHandler(true)
    }
}

// SwiftUI 挂载 AVKit 要求的内嵌图层，跨 App 窗口本身完全由系统管理。
@MainActor
struct PiPLyricSurface: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.source = layer
        view.layer.addSublayer(layer)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {}

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        if view.source?.superlayer === view.layer { view.source?.removeFromSuperlayer() }
    }

    final class Surface: UIView {
        weak var source: AVSampleBufferDisplayLayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            source?.frame = bounds
            CATransaction.commit()
        }
    }
}
