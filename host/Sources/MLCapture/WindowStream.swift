// One low-resolution ScreenCaptureKit stream per full-detail window (D25): at most 2 frames a second,
// and only when the window's pixels change (idle frames are skipped). Each complete frame is copied out
// of its buffer and handed over as a PixelImage. Needs Screen Recording (the host asks once, D121).

import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

public final class WindowStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let windowID: CGWindowID
    private let queue: DispatchQueue
    private let onFrame: (PixelImage) -> Void
    private let onStop: (String) -> Void
    private var stream: SCStream?
    private var scale: CGFloat
    private var size: CGSize = .zero
    private var origin: CGPoint = .zero

    /// - onFrame / onStop are called on `queue`.
    public init(windowID: CGWindowID, scale: CGFloat, queue: DispatchQueue,
                onFrame: @escaping (PixelImage) -> Void, onStop: @escaping (String) -> Void) {
        self.windowID = windowID; self.scale = scale; self.queue = queue; self.onFrame = onFrame; self.onStop = onStop
    }

    public static var permitted: Bool { CGPreflightScreenCaptureAccess() }
    @discardableResult public static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    public func start() {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, error in
            guard let self else { return }
            guard let w = content?.windows.first(where: { $0.windowID == self.windowID }) else {
                self.queue.async { self.onStop(error.map { "\($0.localizedDescription)" } ?? "window not shareable") }
                return
            }
            self.queue.async { self.begin(w) }
        }
    }

    private func begin(_ w: SCWindow) {
        size = w.frame.size
        origin = w.frame.origin
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: config(), delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        } catch {
            onStop("\(error.localizedDescription)"); return
        }
        stream = s
        s.startCapture { [weak self] error in
            if let error, let self { self.queue.async { self.onStop(error.localizedDescription) } }
        }
    }

    private func config() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = max(1, Int(size.width * scale))
        c.height = max(1, Int(size.height * scale))
        c.minimumFrameInterval = CMTime(value: 1, timescale: 2)   // ≤ 2 fps (D25, tune)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.showsCursor = false
        c.queueDepth = 3
        c.ignoreShadowsSingleWindow = true
        c.colorSpaceName = CGColorSpace.sRGB
        return c
    }

    /// Follows the window's frame (screen points) and the resolution the clients asked for.
    public func update(frame: CGRect, scale newScale: CGFloat) {
        origin = frame.origin
        guard frame.size != size || newScale != scale, let stream else { return }
        size = frame.size; scale = newScale
        stream.updateConfiguration(config()) { _ in }
    }

    public func stop() {
        stream?.stopCapture { _ in }
        stream = nil
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [weak self] in self?.onStop(error.localizedDescription) }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sb.imageBuffer else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), bpr = CVPixelBufferGetBytesPerRow(buffer)
        // The content rect is in points; the buffer holds `scale` pixels per point, and the window is
        // shrunk by `contentScale` when it's bigger than the configured size.
        var content = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        if let d = attachments.first?[.contentRect], let r = CGRect(dictionaryRepresentation: d as! CFDictionary) { content = r }
        let contentScale = (attachments.first?[.contentScale] as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 1
        let k = scale * contentScale
        let image = PixelImage(width: min(w, Int((content.maxX * scale).rounded())), height: min(h, Int((content.maxY * scale).rounded())),
                               bytesPerRow: bpr, data: Data(bytes: base, count: bpr * h), scale: k,
                               origin: CGPoint(x: origin.x - content.minX * scale / k, y: origin.y - content.minY * scale / k))
        onFrame(image)
    }
}
