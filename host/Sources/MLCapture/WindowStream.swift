// One ScreenCaptureKit stream per full-detail window (D25, D138), delivering frames only when the window's
// pixels change (idle frames are skipped). Video viewers raise the frame rate (default 30) and get each
// buffer as it is (`onBuffer`, for the encoders); the sampler gets a copied PixelImage at most twice a
// second. Needs Screen Recording (the host asks once, D121).

import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

public final class WindowStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let windowID: CGWindowID
    private let queue: DispatchQueue
    private let onFrame: (PixelImage) -> Void
    private let onStop: (String) -> Void
    /// Each complete frame for the video encoders: the buffer, the window's size in points, capture time (µs).
    public var onBuffer: ((CVPixelBuffer, CGSize, UInt64, [CGRect]?) -> Void)?
    /// Frames per second the stream delivers (2 for sampling only; video viewers raise it).
    private var fps: Int = 2
    /// Lossless viewers get the window server's own colours (tagged with the display's profile), not a
    /// conversion to sRGB: converting twice (here and on the client) would round differently than the Mac.
    public var nativeColor = false { didSet { if nativeColor != oldValue, let stream { stream.updateConfiguration(config()) { _ in } } } }
    /// The ICC profile of the display the window is on: native buffers carry the display's own values.
    private var displayProfile: (id: CGDirectDisplayID, icc: CFData)?
    private var lastImage = DispatchTime(uptimeNanoseconds: 0)
    private var stream: SCStream?
    /// Pixels per point the clients asked for; the capture uses at most the display's own scale
    /// (ScreenCaptureKit doesn't upsample: a 1× display gives 1 pixel per point, which is also what 1-1 means).
    private var scale: CGFloat
    private var displayScale: CGFloat = 2
    private var effectiveScale: CGFloat { min(scale, displayScale) }
    private var size: CGSize = .zero
    private var origin: CGPoint = .zero

    /// - onFrame / onStop are called on `queue`.
    public init(windowID: CGWindowID, scale: CGFloat, queue: DispatchQueue,
                onFrame: @escaping (PixelImage) -> Void, onStop: @escaping (String) -> Void) {
        self.windowID = windowID; self.scale = scale; self.queue = queue; self.onFrame = onFrame; self.onStop = onStop
    }

    static let debug = ProcessInfo.processInfo.environment["ML_STREAM_DEBUG"] != nil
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
        c.width = max(1, Int((size.width * effectiveScale).rounded()))
        c.height = max(1, Int((size.height * effectiveScale).rounded()))
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))   // ≤ 2 fps for sampling (D25), more for video (D138)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.showsCursor = false
        c.queueDepth = 5
        c.ignoreShadowsSingleWindow = true
        if !nativeColor { c.colorSpaceName = CGColorSpace.sRGB }
        return c
    }

    /// Follows the window's position (screen points), the resolution the clients asked for, and the frame
    /// rate. The size comes from the capture itself (`resizeIfNeeded`): some apps report stale bounds to
    /// the window server and the AX tree, and video must match the real window (D138).
    public func update(frame: CGRect, scale newScale: CGFloat, fps newFps: Int? = nil) {
        origin = frame.origin
        let f = newFps ?? fps
        guard newScale != scale || f != fps, let stream else { scale = newScale; fps = f; return }
        scale = newScale; fps = f
        stream.updateConfiguration(config()) { _ in }
    }

    /// The real window from a frame: its size in points is the content rect over the content scale (a
    /// window bigger than the configured size is shrunk, a smaller one doesn't fill it), and the display's
    /// scale factor says how many real pixels a point has. Reconfigures to fit exactly.
    private func resizeIfNeeded(content: CGRect, contentScale: CGFloat, scaleFactor: CGFloat) -> Bool {
        let real = CGSize(width: (content.width / contentScale).rounded(), height: (content.height / contentScale).rounded())
        let sf = scaleFactor > 0 ? scaleFactor : displayScale
        guard real.width >= 1, real.height >= 1, let stream else { return false }
        guard abs(real.width - size.width) > 0.5 || abs(real.height - size.height) > 0.5 || sf != displayScale else { return false }
        size = real; displayScale = sf
        stream.updateConfiguration(config()) { _ in }
        return true
    }

    /// The profile of the display under the window's top-left corner (cached per display).
    private func profile() -> CFData? {
        var id: CGDirectDisplayID = 0
        var n: UInt32 = 0
        guard CGGetDisplaysWithPoint(CGPoint(x: origin.x + 1, y: origin.y + 1), 1, &id, &n) == .success, n == 1 else { return displayProfile?.icc }
        if let p = displayProfile, p.id == id { return p.icc }
        guard let icc = CGDisplayCopyColorSpace(id).copyICCData() else { return nil }
        displayProfile = (id, icc)
        return icc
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
        let contentScale0 = (attachments.first?[.contentScale] as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 1
        var content0 = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        if let d = attachments.first?[.contentRect], let r = CGRect(dictionaryRepresentation: d as! CFDictionary) { content0 = r }
        let sf = attachments.first?[.scaleFactor] as? CGFloat ?? 0
        if Self.debug {
            print("stream \(windowID): buffer \(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer)), configured \(size) × \(effectiveScale), contentRect \(content0), contentScale \(contentScale0), scaleFactor \(sf)")
        }
        // Letterboxed, shrunk or at another scale: skip this frame; the next one comes at the window's real size.
        if resizeIfNeeded(content: content0, contentScale: contentScale0, scaleFactor: sf) { return }
        if nativeColor, let icc = profile() { CVBufferSetAttachment(buffer, kCVImageBufferICCProfileKey, icc, .shouldPropagate) }
        if let onBuffer {
            let k = effectiveScale * contentScale0
            let points = CGSize(width: CGFloat(CVPixelBufferGetWidth(buffer)) / k, height: CGFloat(CVPixelBufferGetHeight(buffer)) / k)
            let dirty = (attachments.first?[.dirtyRects] as? [Any])?.compactMap { v -> CGRect? in
                if let d = v as? NSDictionary { return CGRect(dictionaryRepresentation: d as CFDictionary) }
                return (v as? NSValue)?.rectValue
            }
            onBuffer(buffer, points, UInt64(Date().timeIntervalSince1970 * 1e6), dirty)
        }
        // The sampler needs at most two frames a second (D25), and copying a frame isn't free.
        let now = DispatchTime.now()
        guard now.uptimeNanoseconds - lastImage.uptimeNanoseconds >= 450_000_000 else { return }
        lastImage = now
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), bpr = CVPixelBufferGetBytesPerRow(buffer)
        // The content rect is in points; the buffer holds `scale` pixels per point, and the window is
        // shrunk by `contentScale` when it's bigger than the configured size.
        var content = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        if let d = attachments.first?[.contentRect], let r = CGRect(dictionaryRepresentation: d as! CFDictionary) { content = r }
        let contentScale = (attachments.first?[.contentScale] as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 1
        let es = effectiveScale
        let k = es * contentScale
        let image = PixelImage(width: min(w, Int((content.maxX * es).rounded())), height: min(h, Int((content.maxY * es).rounded())),
                               bytesPerRow: bpr, data: Data(bytes: base, count: bpr * h), scale: k,
                               origin: CGPoint(x: origin.x - content.minX * es / k, y: origin.y - content.minY * es / k))
        onFrame(image)
    }
}
