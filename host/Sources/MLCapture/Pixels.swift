// Pixels for the faithful look (D16, D25, D137): background fills sampled from a window capture, and
// icons, images and custom-drawn views cut out of it as content-hashed patches. Pure logic over a
// captured frame, so it runs off the AX queues and can be tested without a screen.

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MLProtocol
import UniformTypeIdentifiers

/// One captured frame of a window: BGRA, `scale` pixels per point, top-left at `origin` (screen points).
public struct PixelImage: @unchecked Sendable {
    public let width: Int, height: Int, bytesPerRow: Int
    public let data: Data
    public let scale: CGFloat
    public let origin: CGPoint

    public init(width: Int, height: Int, bytesPerRow: Int, data: Data, scale: CGFloat, origin: CGPoint) {
        self.width = width; self.height = height; self.bytesPerRow = bytesPerRow; self.data = data; self.scale = scale; self.origin = origin
    }

    /// The pixel rectangle for a frame in screen points, clipped to the image.
    func pixelRect(_ r: CGRect) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        let x0 = max(0, Int(((r.minX - origin.x) * scale).rounded(.down))), y0 = max(0, Int(((r.minY - origin.y) * scale).rounded(.down)))
        let x1 = min(width, Int(((r.maxX - origin.x) * scale).rounded(.up))), y1 = min(height, Int(((r.maxY - origin.y) * scale).rounded(.up)))
        return x1 > x0 && y1 > y0 ? (x0, y0, x1, y1) : nil
    }

    /// RGBA at a pixel (from BGRA).
    func rgba(_ x: Int, _ y: Int, _ p: UnsafeRawBufferPointer) -> UInt32 {
        let i = y * bytesPerRow + x * 4
        let r: UInt32 = UInt32(p[i + 2]) << 24, g: UInt32 = UInt32(p[i + 1]) << 16
        let b: UInt32 = UInt32(p[i]) << 8, a: UInt32 = UInt32(p[i + 3])
        return r | g | b | a
    }
}

/// What a frame says about one node: its background and its patch, if it has one.
public struct PixelFields: Equatable, Sendable {
    public var fill: UInt32 = 0          // RGBA; 0 = none (the parent's shows through)
    public var icon = Data()             // patch hash; empty = none
    public init(fill: UInt32 = 0, icon: Data = Data()) { self.fill = fill; self.icon = icon }
}

/// A node as the sampler needs it, taken from the latest tree on the host queue.
public struct PixelRegion: Sendable {
    public var id: UInt32
    public var parent: UInt32           // 0 for the root
    public var frame: CGRect            // screen points
    public var wantsFill: Bool
    public var wantsPatch: Bool
}

public enum PixelSampler {
    /// Patches bigger than this many pixels on a side are scaled down, and those over 256 go as JPEG.
    static let maxPatchSide = 1024
    static let pngMaxSide = 256

    /// The regions of a tree: fills for containers and controls, patches for images, opaque regions and
    /// icon-only buttons (D137).
    public static func regions(_ root: CNode) -> [PixelRegion] {
        var out: [PixelRegion] = []
        root.walk { n, parent in
            guard n.frame.width >= 1, n.frame.height >= 1 else { return }
            let patch = wantsPatch(n)
            out.append(PixelRegion(id: n.id, parent: parent?.id ?? 0, frame: n.frame,
                                   wantsFill: !patch && fillKinds.contains(n.kind), wantsPatch: patch))
        }
        return out
    }

    static let fillKinds: Set<MLKind> = [.window, .modal, .group, .toolbar, .split, .scroll, .list, .table, .outline, .row, .cell,
                                         .tabs, .button, .popup, .comboBox, .textField, .textArea, .webArea, .menu]

    static func wantsPatch(_ n: CNode) -> Bool {
        switch n.kind {
        case .image, .opaque: return true
        // Icon-only controls: the glyph is drawn by the control, and AX only gives its description.
        case .button, .toggle, .tab, .radio, .popup:
            return !n.hasTitle && n.children.isEmpty && n.frame.width <= 64 && n.frame.height <= 64
        default: return false
        }
    }

    /// Fills and patches for every region. New patches are added to `store`; a patch whose pixels are
    /// already there isn't encoded again.
    public static func sample(_ image: PixelImage, _ regions: [PixelRegion], store: BlobStore) -> [UInt32: PixelFields] {
        var out: [UInt32: PixelFields] = [:]
        var effective: [UInt32: UInt32] = [:]   // the colour behind each node, for "differs from the parent"
        image.data.withUnsafeBytes { p in
            for r in regions {
                var f = PixelFields()
                let behind = effective[r.parent] ?? 0
                if r.wantsFill, let c = dominant(image, p, r.frame), r.parent == 0 || !close(c, behind) {
                    f.fill = c
                }
                effective[r.id] = f.fill != 0 ? f.fill : behind
                if r.wantsPatch, let h = patch(image, p, r.frame, store: store) { f.icon = h }
                if f != PixelFields() { out[r.id] = f }
            }
        }
        return out
    }

    /// The most common colour inside `rect`, if it covers at least 40% of the samples. Children aren't cut
    /// out: text and icons are small next to the background, and containers often cover their parent.
    /// Samples a grid of up to ~24×24 points; colours are binned at 5 bits per channel, then averaged.
    static func dominant(_ img: PixelImage, _ p: UnsafeRawBufferPointer, _ rect: CGRect) -> UInt32? {
        guard let r = img.pixelRect(rect) else { return nil }
        let step = max(1, max(r.x1 - r.x0, r.y1 - r.y0) / 24)
        var bins: [UInt32: (n: Int, r: Int, g: Int, b: Int, a: Int)] = [:]
        var total = 0
        var y = r.y0 + step / 2
        while y < r.y1 {
            var x = r.x0 + step / 2
            while x < r.x1 {
                let c = img.rgba(x, y, p)
                let kr: UInt32 = (c >> 27) << 15, kg: UInt32 = ((c >> 19) & 31) << 10
                let kb: UInt32 = ((c >> 11) & 31) << 5, ka: UInt32 = (c >> 3) & 31
                let key: UInt32 = kr | kg | kb | ka
                var e = bins[key] ?? (0, 0, 0, 0, 0)
                e.n += 1; e.r += Int(c >> 24); e.g += Int((c >> 16) & 255); e.b += Int((c >> 8) & 255); e.a += Int(c & 255)
                bins[key] = e
                total += 1
                x += step
            }
            y += step
        }
        guard total >= 4, let top = bins.values.max(by: { $0.n < $1.n }), top.n * 5 >= total * 2 else { return nil }
        func avg(_ v: Int) -> UInt32 { UInt32((Double(v) / Double(top.n)).rounded()) }
        let cr: UInt32 = avg(top.r) << 24, cg: UInt32 = avg(top.g) << 16, cb: UInt32 = avg(top.b) << 8
        return cr | cg | cb | max(1, avg(top.a))
    }

    static func close(_ a: UInt32, _ b: UInt32) -> Bool {
        for i in 0..<4 {
            let shift = UInt32(i * 8)
            let x = Int((a >> shift) & 255), y = Int((b >> shift) & 255)
            if abs(x - y) > 6 { return false }
        }
        return true
    }

    /// Cuts `rect` out, hashes its pixels (SHA-256 of the top 5 bits per channel, first 16 bytes) and
    /// stores it encoded if it's new.
    static func patch(_ img: PixelImage, _ p: UnsafeRawBufferPointer, _ rect: CGRect, store: BlobStore) -> Data? {
        guard let r = img.pixelRect(rect) else { return nil }
        let w = r.x1 - r.x0, h = r.y1 - r.y0
        var px = Data(count: w * h * 4)
        px.withUnsafeMutableBytes { d in
            for row in 0..<h {
                let src = (r.y0 + row) * img.bytesPerRow + r.x0 * 4
                d.baseAddress!.advanced(by: row * w * 4).copyMemory(from: p.baseAddress!.advanced(by: src), byteCount: w * 4)
            }
        }
        // Hashed at 5 bits per channel: translucent backgrounds (sidebars, toolbars) blend in whatever is
        // behind the window, and those small shifts shouldn't make a new patch.
        var hasher = SHA256()
        withUnsafeBytes(of: UInt32(w).littleEndian) { hasher.update(bufferPointer: $0) }
        var coarse = px
        coarse.withUnsafeMutableBytes { b in for i in b.indices { b[i] &= 0xF8 } }
        hasher.update(data: coarse)
        let hash = Data(hasher.finalize().prefix(16))
        if store.contains(hash) { return hash }
        guard let blob = encode(px, width: w, height: h) else { return nil }
        var b = blob
        b.hash = hash
        store.put(b)
        return hash
    }

    /// PNG for icons and flat UI, JPEG for big regions (photos, canvases), scaled down past 1024 px.
    static func encode(_ bgra: Data, width w: Int, height h: Int) -> MLBlob? {
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: bgra as CFData),
              var image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        if max(w, h) > maxPatchSide {
            let k = CGFloat(maxPatchSide) / CGFloat(max(w, h))
            let sw = max(1, Int(CGFloat(w) * k)), sh = max(1, Int(CGFloat(h) * k))
            guard let ctx = CGContext(data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue) else { return nil }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            guard let scaled = ctx.makeImage() else { return nil }
            image = scaled
        }
        let jpeg = max(w, h) > pngMaxSide
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, (jpeg ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary : nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        var b = MLBlob()
        b.format = jpeg ? .jpeg : .png
        b.width = UInt32(image.width); b.height = UInt32(image.height)
        b.data = out as Data
        return b
    }
}

/// Encoded patches by hash, for BlobRequests (D13). Least recently used go first past `limit` bytes.
public final class BlobStore: @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [Data: MLBlob] = [:]
    private var order: [Data] = []
    private var bytes = 0
    public let limit: Int
    public init(limit: Int = 64 << 20) { self.limit = limit }

    public func contains(_ h: Data) -> Bool { lock.lock(); defer { lock.unlock() }; return blobs[h] != nil }

    public func get(_ h: Data) -> MLBlob? {
        lock.lock(); defer { lock.unlock() }
        guard let b = blobs[h] else { return nil }
        if let i = order.firstIndex(of: h) { order.remove(at: i); order.append(h) }
        return b
    }

    public func put(_ b: MLBlob) {
        lock.lock(); defer { lock.unlock() }
        guard blobs[b.hash] == nil else { return }
        blobs[b.hash] = b; order.append(b.hash); bytes += b.data.count
        while bytes > limit, order.count > 1 {
            let old = order.removeFirst()
            bytes -= blobs.removeValue(forKey: old)?.data.count ?? 0
        }
    }

    public var count: Int { lock.lock(); defer { lock.unlock() }; return blobs.count }
    public var totalBytes: Int { lock.lock(); defer { lock.unlock() }; return bytes }
}
