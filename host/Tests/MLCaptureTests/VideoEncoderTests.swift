import CoreMedia
import ImageIO
import VideoToolbox
import XCTest
import MLProtocol
@testable import MLCapture

/// Encodes a synthetic window frame and decodes it the way the clients will (D138).
final class VideoEncoderTests: XCTestCase {
    /// BGRA, left half a dark grey, right half orange, a white bar across the top.
    private func frame(_ w: Int = 640, _ h: Int = 400) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        let b = pb!
        CVPixelBufferLockBaseAddress(b, [])
        let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), bpr = CVPixelBufferGetBytesPerRow(b)
        for y in 0..<h { for x in 0..<w {
            let p = base + y * bpr + x * 4
            let (r, g, bl): (UInt8, UInt8, UInt8) = y < 40 ? (255, 255, 255) : x < w / 2 ? (40, 40, 40) : (255, 140, 0)
            p[0] = bl; p[1] = g; p[2] = r; p[3] = 255
        } }
        CVPixelBufferUnlockBaseAddress(b, [])
        return b
    }

    private func encode(_ codec: MLVideoCodec, frames n: Int = 3) -> [EncodedFrame] {
        var out: [EncodedFrame] = []
        let lock = NSLock()
        let enc = VideoEncoder(codec: codec) { f in lock.lock(); out.append(f); lock.unlock() }
        let b = frame()
        for i in 0..<n { enc.encode(b, points: CGSize(width: 320, height: 200), captureUs: UInt64(i) * 33_333) }
        enc.flush()
        return out
    }

    func testJPEGFramesAreWholeImages() throws {
        let frames = encode(.jpeg)
        XCTAssertEqual(frames.count, 3)
        let f = try XCTUnwrap(frames.first)
        XCTAssertTrue(f.keyframe); XCTAssertEqual(f.points.width, 320)
        let src = try XCTUnwrap(CGImageSourceCreateWithData(f.data as CFData, nil))
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual(img.width, 640); XCTAssertEqual(img.height, 400)
        let px = pixel(img, 480, 200)
        XCTAssertEqual(Int(px.r), 255, accuracy: 12); XCTAssertEqual(Int(px.g), 140, accuracy: 12); XCTAssertEqual(Int(px.b), 0, accuracy: 12)
    }

    func testH264AnnexBDecodes() throws {
        let frames = encode(.h264)
        XCTAssertGreaterThanOrEqual(frames.count, 1)
        let first = try XCTUnwrap(frames.first)
        XCTAssertTrue(first.keyframe)
        let nals = Self.split(first.data)
        XCTAssertEqual(nals.map { $0[0] & 0x1F }.prefix(2), [7, 8])          // SPS, PPS before the IDR
        XCTAssertTrue(nals.contains { $0[0] & 0x1F == 5 })
        if frames.count > 1 { XCTAssertFalse(frames[1].keyframe) }
        let img = try XCTUnwrap(Self.decodeH264(first.data))
        XCTAssertEqual(CVPixelBufferGetWidth(img), 640); XCTAssertEqual(CVPixelBufferGetHeight(img), 400)
        var cg: CGImage?
        VTCreateCGImageFromCVPixelBuffer(img, options: nil, imageOut: &cg)
        let px = pixel(try XCTUnwrap(cg), 480, 200)
        XCTAssertEqual(Int(px.r), 255, accuracy: 16); XCTAssertEqual(Int(px.g), 140, accuracy: 16); XCTAssertEqual(Int(px.b), 0, accuracy: 16)
        let dark = pixel(cg!, 100, 200)
        XCTAssertEqual(Int(dark.r), 40, accuracy: 10)
    }

    /// Lossless: a keyframe plus a dirty-rect tile rebuild the source exactly, alpha included.
    func testPNGTilesRebuildTheFrameExactly() throws {
        var frames: [EncodedFrame] = []
        let enc = VideoEncoder(codec: .pngTiles) { frames.append($0) }
        let b = frame(320, 200)
        // Transparent corner pixel, like a window's rounded corner.
        CVPixelBufferLockBaseAddress(b, []); let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
        let bpr = CVPixelBufferGetBytesPerRow(b)
        for i in 0..<4 { base[i] = 0 }
        CVPixelBufferUnlockBaseAddress(b, [])
        enc.encode(b, points: CGSize(width: 160, height: 100), captureUs: 0, dirty: nil)
        // Change a 30×20 block and say so.
        CVPixelBufferLockBaseAddress(b, [])
        for y in 100..<120 { for x in 50..<80 { let p = base + y * bpr + x * 4; p[0] = 200; p[1] = 10; p[2] = 90; p[3] = 255 } }
        CVPixelBufferUnlockBaseAddress(b, [])
        enc.encode(b, points: CGSize(width: 160, height: 100), captureUs: 1, dirty: [CGRect(x: 50, y: 100, width: 30, height: 20)])
        XCTAssertEqual(frames.count, 2)
        XCTAssertTrue(frames[0].keyframe); XCTAssertEqual(frames[0].tiles.count, 1)
        XCTAssertFalse(frames[1].keyframe); XCTAssertEqual(frames[1].tiles.map { [$0.x, $0.y] }, [[50, 100]])
        XCTAssertLessThan(frames[1].tiles[0].png.count, frames[0].tiles[0].png.count)
        // Rebuild: draw the tiles in order into an empty BGRA canvas, compare with the source.
        var canvas = [UInt8](repeating: 0, count: 320 * 200 * 4)
        let ctx = CGContext(data: &canvas, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 320 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        ctx.setBlendMode(.copy)
        for f in frames { for t in f.tiles {
            let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(t.png as CFData, nil)!, 0, nil)!
            ctx.draw(img, in: CGRect(x: t.x, y: 200 - t.y - img.height, width: img.width, height: img.height))
        } }
        CVPixelBufferLockBaseAddress(b, .readOnly)
        var diffs = 0
        for y in 0..<200 { for x in 0..<320 { for c in 0..<4 where canvas[(y * 320 + x) * 4 + c] != base[y * bpr + x * 4 + c] { diffs += 1 } } }
        CVPixelBufferUnlockBaseAddress(b, .readOnly)
        XCTAssertEqual(diffs, 0)
    }

    func testCornerRadiusFromAlpha() {
        // A 300×200 frame, opaque except outside a 24-pixel corner radius: 12 points at 2 pixels per point.
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 300, 200, kCVPixelFormatType_32BGRA, nil, &pb)
        let b = pb!
        CVPixelBufferLockBaseAddress(b, [])
        let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), bpr = CVPixelBufferGetBytesPerRow(b)
        let r = 24.0
        for y in 0..<200 { for x in 0..<300 {
            let cx = Double(x) + 0.5, cy = Double(y) + 0.5
            let outside = cx < r && cy < r && (cx - r) * (cx - r) + (cy - r) * (cy - r) > r * r
            base[y * bpr + x * 4 + 3] = outside ? 0 : 255
        } }
        CVPixelBufferUnlockBaseAddress(b, [])
        XCTAssertEqual(Double(VideoEncoder.cornerRadius(b, pixelsPerPoint: 2)), 12, accuracy: 1.5)
    }

    private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        var buf = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return (buf[0], buf[1], buf[2])
    }

    /// Annex B → NAL units (start codes 00 00 01 / 00 00 00 01).
    static func split(_ d: Data) -> [Data] {
        let b = [UInt8](d)
        var starts: [(at: Int, len: Int)] = []
        var i = 0
        while i + 3 <= b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 { starts.append((i + 3, 3)); i += 3 }
            else if i + 4 <= b.count, b[i] == 0, b[i + 1] == 0, b[i + 2] == 0, b[i + 3] == 1 { starts.append((i + 4, 4)); i += 4 }
            else { i += 1 }
        }
        return starts.enumerated().map { k, s in
            let end = k + 1 < starts.count ? starts[k + 1].at - starts[k + 1].len : b.count
            return Data(b[s.at..<end])
        }
    }

    /// What a phone does with a keyframe: parameter sets → format, the rest → AVCC sample → decoder.
    static func decodeH264(_ annexB: Data) -> CVPixelBuffer? {
        let nals = split(annexB)
        guard let sps = nals.first(where: { $0[0] & 0x1F == 7 }), let pps = nals.first(where: { $0[0] & 0x1F == 8 }) else { return nil }
        var format: CMFormatDescription?
        let ok = sps.withUnsafeBytes { s in pps.withUnsafeBytes { p in
            let ptrs = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: ptrs,
                                                                       parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
        } }
        guard ok == noErr, let format else { return nil }
        var avcc = Data()
        for n in nals where ![7, 8].contains(n[0] & 0x1F) {
            var len = UInt32(n.count).bigEndian
            avcc.append(Data(bytes: &len, count: 4)); avcc.append(n)
        }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: avcc.count, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { return nil }
        _ = avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count) }
        var sample: CMSampleBuffer?
        var size = avcc.count
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                                  sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        var session: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                     imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary,
                                     outputCallback: nil, decompressionSessionOut: &session)
        guard let session, let sample else { return nil }
        var result: CVPixelBuffer?
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr { result = image }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        VTDecompressionSessionInvalidate(session)
        return result
    }
}
