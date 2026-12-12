// Window pixels as video (D138): the window's real pixels, so a window looks exactly like it does on the
// Mac. VideoToolbox encodes each captured frame: JPEG (every frame stands alone; the desktop simulator) or
// H.264 (phones; real time, no frame reordering, Annex B with SPS/PPS on every keyframe so a decoder can
// start at any keyframe). Frames only come when the window's pixels change, so a still window costs nothing.

import CoreMedia
import ImageIO
import Foundation
import MLProtocol
import VideoToolbox

public struct EncodedFrame: @unchecked Sendable {
    public let codec: MLVideoCodec
    public let keyframe: Bool
    public let width: Int
    public let height: Int
    public let captureUs: UInt64
    /// The window's size in points (pixels per point = width / points.width).
    public let points: CGSize
    /// The window's corner radius in points (video has no alpha, so the client clips to it).
    public var cornerRadius: CGFloat = 0
    public let data: Data
    /// PNG tiles (x, y in pixels) for VIDEO_CODEC_PNG_TILES; `data` is empty then.
    public var tiles: [(x: Int, y: Int, png: Data)] = []
}

public final class VideoEncoder: @unchecked Sendable {
    public let codec: MLVideoCodec
    private let onFrame: (EncodedFrame) -> Void
    private var session: VTCompressionSession?
    private var size = (w: 0, h: 0)
    private var forceKey = true
    private let lock = NSLock()
    public private(set) var errors = 0

    /// `onFrame` is called on a VideoToolbox thread.
    public init(codec: MLVideoCodec, onFrame: @escaping (EncodedFrame) -> Void) {
        self.codec = codec; self.onFrame = onFrame
    }

    deinit { invalidate() }

    public static let supported: [MLVideoCodec] = [.pngTiles, .h264, .jpeg]

    /// The next frame is a keyframe (a new viewer, a dropped frame, or a decoder asking).
    public func requestKeyframe() { lock.lock(); forceKey = true; lock.unlock() }

    /// - dirty: the regions that changed since the previous frame, in pixels (nil = all of it). Only
    ///   VIDEO_CODEC_PNG_TILES uses them; it encodes synchronously on the caller's queue.
    public func encode(_ buffer: CVPixelBuffer, points: CGSize, cornerRadius: CGFloat = 0, captureUs: UInt64, dirty: [CGRect]? = nil) {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        if codec == .pngTiles { encodeTiles(buffer, points: points, cornerRadius: cornerRadius, captureUs: captureUs, dirty: dirty); return }
        if session == nil || size != (w, h) {
            invalidate()
            guard let s = makeSession(width: w, height: h) else { errors += 1; return }
            session = s; size = (w, h); requestKeyframe()
        }
        guard let session else { return }
        lock.lock(); let key = forceKey; forceKey = false; lock.unlock()
        let props = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let pts = CMTime(value: CMTimeValue(captureUs), timescale: 1_000_000)
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: pts, duration: .invalid,
                                                     frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard let self else { return }
            guard status == noErr, let sample else { self.errors += 1; self.requestKeyframe(); return }
            if var frame = self.package(sample, captureUs: captureUs, points: points, width: w, height: h) { frame.cornerRadius = cornerRadius; self.onFrame(frame) }
        }
        if status != noErr { errors += 1; requestKeyframe() }
    }

    // MARK: Lossless tiles (VIDEO_CODEC_PNG_TILES)

    private var tileSize = (w: 0, h: 0)

    private func encodeTiles(_ buffer: CVPixelBuffer, points: CGSize, cornerRadius: CGFloat, captureUs: UInt64, dirty: [CGRect]?) {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        lock.lock(); var key = forceKey || tileSize != (w, h) || dirty == nil; forceKey = false; lock.unlock()
        tileSize = (w, h)
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        var rects = key ? [frame] : Self.merge(dirty!.map { $0.integral.intersection(frame) }.filter { !$0.isEmpty })
        if rects.isEmpty { return }   // nothing changed
        // Most of the window changed: one tile is simpler and about as big.
        if !key, rects.reduce(0, { $0 + $1.width * $1.height }) > frame.width * frame.height * 0.6 { rects = [frame]; key = true }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        var tiles: [(x: Int, y: Int, png: Data)] = []
        // The buffer's own colour space (the display's profile when captured natively), embedded in each PNG.
        let space = CVImageBufferCreateColorSpaceFromAttachments(CVBufferCopyAttachments(buffer, .shouldPropagate) ?? [:] as CFDictionary)?.takeRetainedValue()
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        for r in rects {
            guard let png = Self.png(base, bytesPerRow: bpr, rect: r, space: space) else { errors += 1; requestKeyframe(); return }
            tiles.append((Int(r.minX), Int(r.minY), png))
        }
        if key, let path = ProcessInfo.processInfo.environment["ML_DUMP_KEYFRAME"], let png = tiles.first?.png { try? png.write(to: URL(fileURLWithPath: path)) }   // debugging 1-1
        var f = EncodedFrame(codec: .pngTiles, keyframe: key, width: w, height: h, captureUs: captureUs, points: points, data: Data())
        f.cornerRadius = cornerRadius; f.tiles = tiles
        onFrame(f)
    }

    /// Overlapping or touching rects merged; many small ones become their bounding box.
    static func merge(_ input: [CGRect]) -> [CGRect] {
        var rects = input
        var changed = true
        while changed {
            changed = false
            outer: for i in rects.indices { for j in rects.indices where j > i {
                if rects[i].insetBy(dx: -8, dy: -8).intersects(rects[j]) {
                    rects[i] = rects[i].union(rects[j]); rects.remove(at: j); changed = true; break outer
                }
            } }
        }
        if rects.count > 24 { return [rects.reduce(rects[0]) { $0.union($1) }] }
        return rects
    }

    /// A region of a BGRA (premultiplied, sRGB) buffer as PNG, alpha kept.
    static func png(_ base: UnsafeMutableRawPointer, bytesPerRow: Int, rect r: CGRect, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> Data? {
        let x = Int(r.minX), y = Int(r.minY), w = Int(r.width), h = Int(r.height)
        guard w > 0, h > 0 else { return nil }
        let rowBytes = w * 4
        var bytes = Data(count: rowBytes * h)
        bytes.withUnsafeMutableBytes { dst in
            for row in 0..<h { memcpy(dst.baseAddress! + row * rowBytes, base + (y + row) * bytesPerRow + x * 4, rowBytes) }
        }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                                  space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Waits until every frame handed to `encode` has come out (tests, and before stopping).
    public func flush() { if let s = session { VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid) } }

    public func invalidate() {
        if let s = session { VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid); VTCompressionSessionInvalidate(s) }
        session = nil
    }

    private func makeSession(width: Int, height: Int) -> VTCompressionSession? {
        let type: CMVideoCodecType = codec == .jpeg ? kCMVideoCodecType_JPEG : codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let spec = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true] as CFDictionary
        var s: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: type, encoderSpecification: spec,
                                         imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                         compressionSessionOut: &s) == noErr, let s else { return nil }
        func set(_ key: CFString, _ value: CFTypeRef) { VTSessionSetProperty(s, key: key, value: value) }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        if codec == .jpeg {
            set(kVTCompressionPropertyKey_Quality, 0.9 as CFNumber)
        } else {
            set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
            set(kVTCompressionPropertyKey_ProfileLevel, codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
            // Text has to survive: ~0.15 bits per pixel at 30 fps is visually lossless for UI (tune).
            let bitrate = max(4_000_000, Int(Double(width * height) * 30 * 0.15))
            set(kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber)
            set(kVTCompressionPropertyKey_DataRateLimits, [bitrate * 2 / 8, 1] as CFArray)   // bytes per second
            set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 240 as CFNumber)
            set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 8 as CFNumber)
            set(kVTCompressionPropertyKey_Quality, 0.85 as CFNumber)
        }
        VTCompressionSessionPrepareToEncodeFrames(s)
        return s
    }

    /// JPEG: the block buffer is a whole JFIF file. H.264/HEVC: length-prefixed NAL units → Annex B, with
    /// the parameter sets in front of every keyframe.
    private func package(_ sample: CMSampleBuffer, captureUs: UInt64, points: CGSize, width: Int, height: Int) -> EncodedFrame? {
        guard let block = sample.dataBuffer else { return nil }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
              let pointer else { return nil }
        let raw = Data(bytes: pointer, count: length)
        if codec == .jpeg { return EncodedFrame(codec: codec, keyframe: true, width: width, height: height, captureUs: captureUs, points: points, data: raw) }

        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var out = Data()
        let startCode: [UInt8] = [0, 0, 0, 1]
        if key, let format = sample.formatDescription {
            for p in Self.parameterSets(format, hevc: codec == .hevc) { out.append(contentsOf: startCode); out.append(p) }
        }
        var i = 0
        while i + 4 <= raw.count {
            let n = raw[raw.startIndex + i ..< raw.startIndex + i + 4].reduce(0) { $0 << 8 | Int($1) }
            i += 4
            guard n > 0, i + n <= raw.count else { break }
            out.append(contentsOf: startCode)
            out.append(raw[raw.startIndex + i ..< raw.startIndex + i + n])
            i += n
        }
        return EncodedFrame(codec: codec, keyframe: key, width: width, height: height, captureUs: captureUs, points: points, data: out)
    }

    static func parameterSets(_ format: CMFormatDescription, hevc: Bool) -> [Data] {
        var count = 0
        let get: (Int, UnsafeMutablePointer<UnsafePointer<UInt8>?>, UnsafeMutablePointer<Int>, UnsafeMutablePointer<Int>?) -> OSStatus = { i, ptr, size, n in
            hevc ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: ptr, parameterSetSizeOut: size, parameterSetCountOut: n, nalUnitHeaderLengthOut: nil)
                 : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: ptr, parameterSetSizeOut: size, parameterSetCountOut: n, nalUnitHeaderLengthOut: nil)
        }
        var p: UnsafePointer<UInt8>?
        var size = 0
        guard get(0, &p, &size, &count) == noErr else { return [] }
        var sets: [Data] = []
        for i in 0..<count {
            guard get(i, &p, &size, nil) == noErr, let p else { continue }
            sets.append(Data(bytes: p, count: size))
        }
        return sets
    }
}

public extension VideoEncoder {
    /// The window's corner radius in points, from the alpha down the left edge (column 0): the first
    /// opaque row y of a circle of radius r satisfies y ≈ r − √r, so r = t² with t = (1 + √(1 + 4y)) / 2.
    /// The edge is used rather than the diagonal because windows can be translucent inside.
    static func cornerRadius(_ buffer: CVPixelBuffer, pixelsPerPoint: CGFloat) -> CGFloat {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA, pixelsPerPoint > 0 else { return 0 }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let n = min(CVPixelBufferGetHeight(buffer), 300)
        for y in 0..<n where base[y * bpr + 3] >= 128 {
            if y == 0 { return 0 }
            let t: Double = (1 + (1 + 4 * Double(y)).squareRoot()) / 2
            let r: Double = t * t
            return CGFloat(r) / pixelsPerPoint
        }
        return 0
    }
}

