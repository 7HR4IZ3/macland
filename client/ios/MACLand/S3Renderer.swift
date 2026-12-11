// Spike S3: stereo + Cardboard SDK lens distortion on the iPhone 11, with Compose text panels
// (S3Scene in shared-ui) placed in degrees. Questions: does it hold 60 fps, and is text sharp
// enough with eye images at ~1.3× (D48)?
//
// Frame: panels redraw into their textures only when changed (D47, D132) and get mipmaps (D49) →
// each eye is drawn into one side-by-side eye texture at `scale` × the eye's screen pixels →
// the Cardboard SDK's Metal distortion renderer warps both eyes onto the drawable.
//
// Runs an automatic pass (each eye scale, measured) and then stays interactive: tap the screen to
// cycle the eye scale; a soak line (fps, GPU, thermal) is printed every 30 s.

import MACLandShared
import MetalKit
import QuartzCore
import UIKit
import simd

final class S3Renderer: NSObject, MTKViewDelegate, BenchRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let panelPipeline: MTLRenderPipelineState
    let reticlePipeline: MTLRenderPipelineState
    let skyPipeline: MTLRenderPipelineState
    let sampler: MTLSamplerState
    let panelContext: MetalPanelContext
    let scene: S3Scene
    var onStatus: (String) -> Void = { _ in }

    static let texPxPerDeg: Float = 20          // panel texture density (D49): ~2× the display's ~10 px/degree
    static let scales: [Float] = [1.0, 1.3, 1.6]
    static let warmup: CFTimeInterval = 3, measure: CFTimeInterval = 12, soakEvery: CFTimeInterval = 30

    // Panels: two mipmapped textures each.
    var textures: [[MTLTexture]] = []
    var front: [Int] = []

    // Cardboard.
    let headTracker: OpaquePointer
    var lensDistortion: OpaquePointer?
    var distortionRenderer: OpaquePointer?
    var paramsChangedCount: Int32 = -1
    var viewer = Viewer.auto
    var builtViewer: Viewer?
    var viewerName = "Cardboard v1 (40°)"
    var tracking = false
    var screenSize = CGSize.zero
    var eyeFromHead: [simd_float4x4] = [matrix_identity_float4x4, matrix_identity_float4x4]
    var projection: [simd_float4x4] = [matrix_identity_float4x4, matrix_identity_float4x4]
    var eyeTexture: MTLTexture?

    // Measurement.
    var scaleIndex = 1
    var phase = -1                 // index into `scales` during the automatic pass, then `scales.count` (interactive)
    var phaseStart: CFTimeInterval = 0
    var lastFrame: CFTimeInterval = 0
    var frameCount = 0
    var intervals: [Double] = []
    var cpuMs: [Double] = []
    var gpuMs: [Double] = []
    var panelDrawMs: [Double] = []
    let gpuLock = NSLock()
    var report: [String] = []
    var soakStart: CFTimeInterval = 0

    var interactive: Bool { phase >= Self.scales.count }

    init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device; self.queue = queue

        func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            d.colorAttachments[0].isBlendingEnabled = true
            d.colorAttachments[0].sourceRGBBlendFactor = .one
            d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            d.colorAttachments[0].sourceAlphaBlendFactor = .one
            d.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let panel = pipeline("sceneVertex", "scenePanel"), let reticle = pipeline("sceneVertex", "sceneReticle"),
              let sky = pipeline("skyVertex", "skyFragment") else { return nil }
        panelPipeline = panel; reticlePipeline = reticle; skyPipeline = sky

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.maxAnisotropy = 4
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        sampler = device.makeSamplerState(descriptor: sd)!

        panelContext = MetalPanelContext(device: device, queue: queue)
        scene = S3Scene(context: panelContext, texPxPerDeg: Self.texPxPerDeg)
        headTracker = CardboardHeadTracker_create()
        super.init()
        // The tracker only reads the motion sensors after resume (missing at first: the pose stayed fixed).
        setTracking(true)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.setTracking(false) }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.setTracking(true) }

        for i in 0..<Int(scene.count) {
            let p = scene.panel(index: Int32(i)).panel
            textures.append([makePanelTexture(Int(p.widthPx), Int(p.heightPx)), makePanelTexture(Int(p.widthPx), Int(p.heightPx))])
            front.append(1)
        }

        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .invalid
        view.framebufferOnly = false   // lets one frame be copied out for checking
        view.preferredFramesPerSecond = 60
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        report = [
            "### S3: Cardboard SDK stereo + distortion, \(UIDevice.current.model) (\(machine())), iOS \(UIDevice.current.systemVersion)", "",
            "- Captured: \(ISO8601DateFormatter().string(from: Date()))",
            "- Cardboard SDK v1.36.0 (Metal distortion renderer, head tracker); 3 Compose panels at 1.3 m (eye chart, a 600 pt reading window, the real faithful panel), textures at \(Int(Self.texPxPerDeg)) px/degree with mipmaps; the faithful panel changes at 30 Hz",
            "- Each eye scale: \(Int(Self.warmup)) s warm-up, \(Int(Self.measure)) s measured. GPU time is the scene + distortion command buffer (Compose's own GPU work is separate).",
            "",
            "| Eye images | Eye texture | Frame interval p50 / p95 / p99 | Frames > 20 ms | CPU per frame p50 / p95 | of which Compose p50 / p95 | GPU per frame p50 / p95 | Thermal |",
            "| --- | --- | --- | ---: | --- | --- | --- | --- |",
        ]
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        CardboardHeadTracker_destroy(headTracker)
        if let lensDistortion { CardboardLensDistortion_destroy(lensDistortion) }
        if let distortionRenderer { CardboardDistortionRenderer_destroy(distortionRenderer) }
    }

    func machine() -> String {
        var info = utsname(); uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func makePanelTexture(_ w: Int, _ h: Int) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: true)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)!
    }

    // MARK: Interaction

    func tap() {
        guard interactive else { return }
        scaleIndex = (scaleIndex + 1) % Self.scales.count
        eyeTexture = nil
        updateModeLabel()
    }

    func recenter() { CardboardHeadTracker_recenter(headTracker) }

    func scanViewer() {
        viewer = .auto   // a scanned viewer is saved by the SDK and picked up through the changed count
        CardboardQrCode_scanQrCodeAndSaveDeviceParams()
    }

    func setViewer(_ index: Int) { viewer = Viewer(rawValue: index) ?? .auto }

    func setTracking(_ on: Bool) {
        guard on != tracking else { return }   // resume twice would register the sensor callbacks twice
        tracking = on
        if on { CardboardHeadTracker_resume(headTracker) } else { CardboardHeadTracker_pause(headTracker) }
    }

    func updateModeLabel() {
        let s = Self.scales[scaleIndex]
        scene.setMode(label: String(format: "%.1f× · ", s) + viewerName + (interactive ? "" : " (measuring)"))
    }

    // MARK: Cardboard setup

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard size != screenSize else { return }
        print("S3: drawable size \(screenSize) → \(size)")
        screenSize = size
        paramsChangedCount = -1   // rebuild the lens distortion for the new size
    }

    /// Viewer parameters: the scanned viewer when there is one, else the SDK's Cardboard v1 (40° per side);
    /// or a built-in wide profile for viewers without a QR code.
    enum Viewer: Int { case auto, v1, wide }

    /// Cardboard 2015-style parameters (60° per side, 64 mm lenses), closer to most current plastic viewers than v1.
    static let wideParams = encodeDeviceParams(vendor: "MACLand", model: "Generic wide (60°)", screenToLens: 0.039,
                                               interLens: 0.0639, fov: [60, 60, 60, 60], trayToLens: 0.035,
                                               distortion: [0.34, 0.55])

    /// Serializes a cardboard.DeviceParams message (proto2 wire format; field numbers as in cardboard_device.proto).
    static func encodeDeviceParams(vendor: String, model: String, screenToLens: Float, interLens: Float, fov: [Float],
                                   trayToLens: Float, distortion: [Float]) -> [UInt8] {
        var out: [UInt8] = []
        func varint(_ v: Int) { var v = v; repeat { out.append(UInt8(v & 0x7f) | (v > 0x7f ? 0x80 : 0)); v >>= 7 } while v > 0 }
        func bytes(_ field: Int, _ b: [UInt8]) { varint(field << 3 | 2); varint(b.count); out += b }
        func floatBytes(_ f: Float) -> [UInt8] { withUnsafeBytes(of: f.bitPattern.littleEndian) { Array($0) } }
        func float(_ field: Int, _ f: Float) { varint(field << 3 | 5); out += floatBytes(f) }
        bytes(1, Array(vendor.utf8)); bytes(2, Array(model.utf8))
        float(3, screenToLens); float(4, interLens)
        bytes(5, fov.flatMap(floatBytes))
        float(6, trayToLens)
        bytes(7, distortion.flatMap(floatBytes))
        return out
    }

    /// Copies a parameter buffer from the SDK. `owned`: the caller must free it (saved params are a new
    /// allocation; the Cardboard v1 params point into a static buffer the SDK keeps, which must NOT be freed:
    /// freeing it corrupted the heap and the next rebuild crashed in LensDistortion::CalculateFov).
    func take(_ buffer: UnsafeMutablePointer<UInt8>?, _ size: Int32, owned: Bool) -> [UInt8]? {
        guard let buffer else { return nil }
        defer { if owned { CardboardQrCode_destroy(buffer) } }
        return size > 0 ? Array(UnsafeBufferPointer(start: buffer, count: Int(size))) : nil
    }

    func deviceParams() -> ([UInt8], String)? {
        var buffer: UnsafeMutablePointer<UInt8>?
        var size: Int32 = 0
        switch viewer {
        case .wide:
            return (Self.wideParams, "generic wide (60°)")
        case .auto:
            CardboardQrCode_getSavedDeviceParams(&buffer, &size)
            if let saved = take(buffer, size, owned: true) { return (saved, "scanned viewer") }
            fallthrough
        case .v1:
            buffer = nil; size = 0
            CardboardQrCode_getCardboardV1DeviceParams(&buffer, &size)
            return take(buffer, size, owned: false).map { ($0, "Cardboard v1 (40°)") }
        }
    }

    func updateDeviceParams() {
        let changed = CardboardQrCode_getDeviceParamsChangedCount()
        guard changed != paramsChangedCount || builtViewer != viewer, screenSize.width > screenSize.height else { return }
        paramsChangedCount = changed
        builtViewer = viewer

        guard let found = deviceParams() else { return }
        let (params, name) = found
        viewerName = name
        if let lensDistortion { CardboardLensDistortion_destroy(lensDistortion) }
        let w = Int32(screenSize.width), h = Int32(screenSize.height)
        lensDistortion = params.withUnsafeBufferPointer { CardboardLensDistortion_create($0.baseAddress, Int32($0.count), w, h) }
        guard let lensDistortion else { return }

        if distortionRenderer == nil {
            var config = CardboardMetalDistortionRendererConfig(
                mtl_device: UInt64(UInt(bitPattern: Unmanaged.passUnretained(device as AnyObject).toOpaque())),
                color_attachment_pixel_format: UInt64(MTLPixelFormat.bgra8Unorm.rawValue),
                depth_attachment_pixel_format: UInt64(MTLPixelFormat.invalid.rawValue),
                stencil_attachment_pixel_format: UInt64(MTLPixelFormat.invalid.rawValue))
            distortionRenderer = CardboardMetalDistortionRenderer_create(&config)
        }
        for eye in [kLeft, kRight] {
            var mesh = CardboardMesh()
            CardboardLensDistortion_getDistortionMesh(lensDistortion, eye, &mesh)
            CardboardDistortionRenderer_setMesh(distortionRenderer, &mesh, eye)
            var m = [Float](repeating: 0, count: 16)
            CardboardLensDistortion_getEyeFromHeadMatrix(lensDistortion, eye, &m)
            eyeFromHead[Int(eye.rawValue)] = Self.matrix(m)
            CardboardLensDistortion_getProjectionMatrix(lensDistortion, eye, 0.1, 100, &m)
            // GL clip space (z in -w…w) → Metal (z in 0…w).
            let zfix = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 0.5, 0), SIMD4(0, 0, 0.5, 1)))
            projection[Int(eye.rawValue)] = zfix * Self.matrix(m)
        }
        eyeTexture = nil
        print("S3: lens distortion for \(viewerName), screen \(w)×\(h)")
        if phase < 0 { nextPhase() } else { updateModeLabel() }
        if interactive { onStatus("Viewer: \(viewerName)") }
    }

    static func matrix(_ m: [Float]) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                                SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])))
    }

    func ensureEyeTexture() -> MTLTexture {
        let s = CGFloat(Self.scales[scaleIndex])
        let w = Int((screenSize.width / 2 * s).rounded()) * 2, h = Int((screenSize.height * s).rounded())
        if let t = eyeTexture, t.width == w, t.height == h { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let t = device.makeTexture(descriptor: d)!
        eyeTexture = t
        return t
    }

    // MARK: Measurement phases

    func pct(_ a: [Double], _ p: Double) -> Double {
        guard !a.isEmpty else { return .nan }
        let s = a.sorted(); return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
    }

    var thermal: String { ["nominal", "fair", "serious", "critical"][ProcessInfo.processInfo.thermalState.rawValue] }

    func takeGpu() -> [Double] { gpuLock.lock(); defer { gpuLock.unlock() }; let g = gpuMs; gpuMs = []; return g }

    func statsLine(label: String) -> String {
        let gpu = takeGpu()
        let late = intervals.filter { $0 > 20 }.count
        let tex = eyeTexture.map { "\($0.width)×\($0.height)" } ?? "?"
        return String(format: "| %@ | %@ | %.1f / %.1f / %.1f ms | %d of %d (%.1f%%) | %.1f / %.1f ms | %.1f / %.1f ms | %.1f / %.1f ms | %@ |",
                      label, tex, pct(intervals, 0.5), pct(intervals, 0.95), pct(intervals, 0.99), late, intervals.count,
                      intervals.isEmpty ? 0 : Double(late) * 100 / Double(intervals.count),
                      pct(cpuMs, 0.5), pct(cpuMs, 0.95), pct(panelDrawMs, 0.5), pct(panelDrawMs, 0.95), pct(gpu, 0.5), pct(gpu, 0.95), thermal)
    }

    func resetStats() { intervals = []; cpuMs = []; panelDrawMs = []; _ = takeGpu() }

    func nextPhase() {
        if phase >= 0 && phase < Self.scales.count {
            let line = statsLine(label: String(format: "%.1f×", Self.scales[phase]))
            report.append(line); print(line)
        }
        phase += 1
        if phase < Self.scales.count {
            scaleIndex = phase
            if phase == 1 { captureFrame = frameCount + 240 }   // a forward-looking frame at 1.3×
            print(String(format: "S3 phase: eye images %.1f×", Self.scales[phase]))
            onStatus("Measuring \(phase + 1) of \(Self.scales.count), looking straight ahead; head tracking starts after (~\(Int(Self.warmup + Self.measure) * (Self.scales.count - phase)) s)")
        } else {
            scaleIndex = 1
            report += ["", "Soak at the scale chosen by tapping (one line every \(Int(Self.soakEvery)) s):", "",
                       "| Elapsed | Eye images | Eye texture | Frame interval p50 / p95 / p99 | Frames > 20 ms | CPU per frame p50 / p95 | of which Compose p50 / p95 | GPU per frame p50 / p95 | Thermal |",
                       "| --- | --- | --- | --- | ---: | --- | --- | --- | --- |"]
            let text = report.joined(separator: "\n")
            print(text)
            saveReport()
            soakStart = CACurrentMediaTime()
            onStatus("Measured. Head tracking on. Tap to change eye scale; viewer: \(viewerName)")
        }
        eyeTexture = nil
        updateModeLabel()
        phaseStart = CACurrentMediaTime()
        resetStats()
    }

    func saveReport() {
        if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? report.joined(separator: "\n").write(to: dir.appendingPathComponent("s3-results.md"), atomically: true, encoding: .utf8)
        }
    }

    // MARK: Frame

    func headView() -> simd_float4x4 {
        var position = [Float](repeating: 0, count: 3)
        var q = [Float](repeating: 0, count: 4)
        let now = Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
        CardboardHeadTracker_getPose(headTracker, now + 50_000_000, kLandscapeLeft, &position, &q)
        let rotation = simd_float4x4(simd_quatf(ix: q[0], iy: q[1], iz: q[2], r: q[3]))
        var translation = matrix_identity_float4x4
        translation.columns.3 = SIMD4(position[0], position[1], position[2], 1)
        return translation * rotation
    }

    static func rotationY(_ a: Float) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(cos(a), 0, -sin(a), 0), SIMD4(0, 1, 0, 0), SIMD4(sin(a), 0, cos(a), 0), SIMD4(0, 0, 0, 1)))
    }

    static func rotationX(_ a: Float) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, cos(a), sin(a), 0), SIMD4(0, -sin(a), cos(a), 0), SIMD4(0, 0, 0, 1)))
    }

    static func translate(_ x: Float, _ y: Float, _ z: Float) -> simd_float4x4 {
        var m = matrix_identity_float4x4; m.columns.3 = SIMD4(x, y, z, 1); return m
    }

    static func scale(_ x: Float, _ y: Float) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4(x, y, 1, 1))
    }

    /// World transform of a panel: faces the viewer at its yaw/pitch, sized to its angular size.
    static func model(_ p: S3Panel) -> simd_float4x4 {
        let rad = Float.pi / 180
        let w = 2 * p.distanceM * tan(p.widthDeg * rad / 2), h = 2 * p.distanceM * tan(p.heightDeg * rad / 2)
        return rotationY(-p.yawDeg * rad) * rotationX(p.pitchDeg * rad) * translate(0, 0, -p.distanceM) * scale(w, h)
    }

    func draw(in view: MTKView) {
        let start = CACurrentMediaTime()
        updateDeviceParams()
        guard phase >= 0, let lensDistortion = lensDistortion, distortionRenderer != nil else { return }
        _ = lensDistortion

        let measuring = start - phaseStart > Self.warmup
        if measuring, lastFrame > 0 { intervals.append((start - lastFrame) * 1000) }
        lastFrame = start
        frameCount += 1
        if !interactive && start - phaseStart > Self.warmup + Self.measure { nextPhase(); return }
        if interactive && start - phaseStart > Self.soakEvery {
            let line = statsLine(label: String(format: "%.1f×", Self.scales[scaleIndex]))
            let row = String(format: "| %.0f s ", start - soakStart) + line
            report.append(row); print(row); saveReport()
            onStatus(String(format: "Soak %.0f s, eye %.1f×, %@", start - soakStart, Self.scales[scaleIndex], thermal))
            phaseStart = start; resetStats()
        }

        // 1. Panels: patches at 30 Hz for the faithful panel; redraw what changed, then mipmaps.
        if frameCount % 2 == 0 { scene.change() }
        let nanos = Int64(start * 1e9)
        var redrawn: [MTLTexture] = []
        var composeMs = 0.0
        for i in 0..<Int(scene.count) {
            let panel = scene.panel(index: Int32(i)).panel
            let back = 1 - front[i]
            if panel.render(texture: textures[i][back], nanoTime: nanos) {
                front[i] = back
                redrawn.append(textures[i][back])
                composeMs += panel.lastDrawMs
            }
        }
        if measuring { panelDrawMs.append(composeMs) }
        guard let cb = queue.makeCommandBuffer() else { return }
        if !redrawn.isEmpty, let blit = cb.makeBlitCommandEncoder() {
            redrawn.forEach { blit.generateMipmaps(for: $0) }
            blit.endEncoding()
        }

        // 2. Both eyes into the side-by-side eye texture.
        let eyes = ensureEyeTexture()
        // The automatic pass looks straight ahead (identity pose) so the panels are always in view.
        let head = interactive ? headView() : matrix_identity_float4x4
        var headRotation = head; headRotation.columns.3 = SIMD4(0, 0, 0, 1)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = eyes
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        let eyeW = Double(eyes.width / 2), eyeH = Double(eyes.height)
        for eye in 0..<2 {
            enc.setViewport(MTLViewport(originX: Double(eye) * eyeW, originY: 0, width: eyeW, height: eyeH, znear: 0, zfar: 1))
            let viewProj = projection[eye] * eyeFromHead[eye] * head
            // Sky: direction from the inverse of the rotation-only view-projection.
            var invSky = (projection[eye] * eyeFromHead[eye] * headRotation).inverse
            enc.setRenderPipelineState(skyPipeline)
            enc.setFragmentBytes(&invSky, length: MemoryLayout<simd_float4x4>.size, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            // Panels.
            enc.setRenderPipelineState(panelPipeline)
            enc.setFragmentSamplerState(sampler, index: 0)
            for i in 0..<Int(scene.count) {
                var mvp = viewProj * Self.model(scene.panel(index: Int32(i)))
                enc.setVertexBytes(&mvp, length: MemoryLayout<simd_float4x4>.size, index: 0)
                enc.setFragmentTexture(textures[i][front[i]], index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            // Reticle: head-locked at 1.3 m, 0.6° across.
            let r = 2 * 1.3 * tan(0.3 * Float.pi / 180)
            var mvp = projection[eye] * eyeFromHead[eye] * Self.translate(0, 0, -1.3) * Self.scale(r, r)
            enc.setRenderPipelineState(reticlePipeline)
            enc.setVertexBytes(&mvp, length: MemoryLayout<simd_float4x4>.size, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()

        // CPU time for the frame's own work (before waiting for a drawable, which blocks until vsync).
        if measuring { cpuMs.append((CACurrentMediaTime() - start) * 1000) }

        // 3. Lens distortion onto the screen (Cardboard SDK).
        guard let screenPass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let screenEnc = cb.makeRenderCommandEncoder(descriptor: screenPass) else { return }
        let texRef = UInt64(UInt(bitPattern: Unmanaged.passUnretained(eyes as AnyObject).toOpaque()))
        var left = CardboardEyeTextureDescription(texture: texRef, left_u: 0, right_u: 0.5, top_v: 1, bottom_v: 0)
        var right = CardboardEyeTextureDescription(texture: texRef, left_u: 0.5, right_u: 1, top_v: 1, bottom_v: 0)
        var target = CardboardMetalDistortionRendererTargetConfig(
            render_command_encoder: UInt64(UInt(bitPattern: Unmanaged.passUnretained(screenEnc as AnyObject).toOpaque())),
            screen_width: Int32(screenSize.width), screen_height: Int32(screenSize.height))
        withUnsafeMutablePointer(to: &target) { t in
            CardboardDistortionRenderer_renderEyeToDisplay(distortionRenderer, UInt64(UInt(bitPattern: t)), 0, 0,
                                                           Int32(screenSize.width), Int32(screenSize.height), &left, &right)
        }
        screenEnc.endEncoding()
        cb.present(drawable)
        if measuring {
            cb.addCompletedHandler { [weak self] cb in
                guard let self, cb.gpuEndTime > cb.gpuStartTime else { return }
                self.gpuLock.lock(); self.gpuMs.append((cb.gpuEndTime - cb.gpuStartTime) * 1000); self.gpuLock.unlock()
            }
        }
        if captureFrame == frameCount { capture(drawable.texture, cb) }
        cb.commit()
    }

    /// Frame to save as Documents/s3-frame.png (what the screen shows, for checking the image).
    var captureFrame = -1

    func capture(_ texture: MTLTexture, _ cb: MTLCommandBuffer) {
        let w = texture.width, h = texture.height, rowBytes = w * 4
        guard let buffer = device.makeBuffer(length: rowBytes * h, options: .storageModeShared),
              let blit = cb.makeBlitCommandEncoder() else { return }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.addCompletedHandler { _ in
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            guard let ctx = CGContext(data: buffer.contents(), width: w, height: h, bitsPerComponent: 8, bytesPerRow: rowBytes,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info.rawValue),
                  let image = ctx.makeImage(), let png = UIImage(cgImage: image).pngData(),
                  let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            try? png.write(to: dir.appendingPathComponent("s3-frame.png"))
            print("S3: saved s3-frame.png")
        }
    }
}
