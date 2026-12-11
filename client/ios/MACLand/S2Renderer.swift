// Spike S2: Compose panels drawn straight into Metal textures (MetalPanel in shared-ui), shown by a
// thin Metal renderer at 60 fps. Each panel has two textures (D47): Compose draws into the back one
// only when the panel changed, then the renderer shows it.
//
// Runs a list of scenarios (panel count × how many change every frame) and reports frame pacing
// and Compose draw times to the screen, stdout and Documents/s2-results.md.

import MACLandShared
import MetalKit
import QuartzCore
import UIKit

struct Scenario {
    let panels: Int
    let changing: Int
    var name: String { "\(panels) panels, \(changing) changing every frame" }
}

final class S2Renderer: NSObject, MTKViewDelegate, BenchRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let panelContext: MetalPanelContext
    var onStatus: (String) -> Void = { _ in }

    static let panelWidth = 1024, panelHeight = 768
    static let scenarios = [
        Scenario(panels: 6, changing: 0), Scenario(panels: 6, changing: 1), Scenario(panels: 6, changing: 3),
        Scenario(panels: 6, changing: 6), Scenario(panels: 12, changing: 2), Scenario(panels: 12, changing: 12),
    ]
    static let warmup: CFTimeInterval = 2, measure: CFTimeInterval = 8

    var scenarioIndex = -1
    var bench: S2Bench?
    var textures: [[MTLTexture]] = []   // [panel][2]
    var front: [Int] = []
    var scenarioStart: CFTimeInterval = 0
    var lastFrame: CFTimeInterval = 0
    var intervals: [Double] = []
    var drawMs: [Double] = []            // per panel draw
    var frameDrawMs: [Double] = []       // all panel draws in one frame
    var report: [String] = []

    init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device; self.queue = queue
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "panelVertex")
        desc.fragmentFunction = library.makeFunction(name: "panelFragment")
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        self.pipeline = pipeline
        panelContext = MetalPanelContext(device: device, queue: queue)
        super.init()
        view.device = device
        view.preferredFramesPerSecond = 60
        view.clearColor = MTLClearColor(red: 0.05, green: 0.07, blue: 0.14, alpha: 1)
        report = [
            "### S2: Compose → Metal texture, \(UIDevice.current.model) (\(machine())), iOS \(UIDevice.current.systemVersion)", "",
            "- Captured: \(ISO8601DateFormatter().string(from: Date()))",
            "- Panels \(Self.panelWidth)×\(Self.panelHeight) px (density 2), real WindowPanel with ~90 nodes; Compose draws straight into the panel's MTLTexture via Skia (no copy); 2 textures per panel; 60 fps MTKView",
            "- Each scenario: \(Int(Self.warmup)) s warm-up, \(Int(Self.measure)) s measured. \"Changing\" panels get a new state (selection, hover, text, progress) every frame.",
            "",
            "| Scenario | Frame interval p50 / p95 / p99 | Frames > 20 ms | Panel draw p50 / p95 | All draws per frame p95 | Thermal |",
            "| --- | --- | ---: | --- | --- | --- |",
        ]
        nextScenario()
    }

    func machine() -> String {
        var info = utsname(); uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func makeTexture() -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Self.panelWidth, height: Self.panelHeight, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)!
    }

    func nextScenario() {
        if scenarioIndex >= 0 { finishScenario() }
        bench?.close()
        scenarioIndex += 1
        guard scenarioIndex < Self.scenarios.count else {
            bench = nil
            let text = report.joined(separator: "\n")
            print(text)
            if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                try? text.write(to: dir.appendingPathComponent("s2-results.md"), atomically: true, encoding: .utf8)
            }
            onStatus(text)
            return
        }
        let s = Self.scenarios[scenarioIndex]
        bench = S2Bench(context: panelContext, count: Int32(s.panels), widthPx: Int32(Self.panelWidth), heightPx: Int32(Self.panelHeight), density: 2)
        textures = (0..<s.panels).map { _ in [makeTexture(), makeTexture()] }
        front = Array(repeating: 1, count: s.panels)
        intervals = []; drawMs = []; frameDrawMs = []
        scenarioStart = CACurrentMediaTime(); lastFrame = 0
        print("S2 scenario: \(s.name)")
        onStatus("Running: \(s.name)")
    }

    func pct(_ a: [Double], _ p: Double) -> Double {
        guard !a.isEmpty else { return .nan }
        let s = a.sorted(); return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
    }

    func finishScenario() {
        let s = Self.scenarios[scenarioIndex]
        let late = intervals.filter { $0 > 20 }.count
        let thermal = ["nominal", "fair", "serious", "critical"][ProcessInfo.processInfo.thermalState.rawValue]
        let line = String(format: "| %@ | %.1f / %.1f / %.1f ms | %d of %d (%.1f%%) | %@ | %.1f ms | %@ |",
                          s.name, pct(intervals, 0.5), pct(intervals, 0.95), pct(intervals, 0.99), late, intervals.count,
                          intervals.isEmpty ? 0 : Double(late) * 100 / Double(intervals.count),
                          drawMs.isEmpty ? "no redraws" : String(format: "%.2f / %.2f ms", pct(drawMs, 0.5), pct(drawMs, 0.95)),
                          pct(frameDrawMs, 0.95).isNaN ? 0 : pct(frameDrawMs, 0.95), thermal)
        report.append(line)
        print(line)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        guard let bench else { return }
        let s = Self.scenarios[scenarioIndex]
        let measuring = now - scenarioStart > Self.warmup
        if measuring, lastFrame > 0 { intervals.append((now - lastFrame) * 1000) }
        lastFrame = now
        if now - scenarioStart > Self.warmup + Self.measure { nextScenario(); return }

        // 1. Content changes (as if patches arrived), then redraw only the panels that changed.
        for i in 0..<s.changing { bench.change(index: Int32(i)) }
        var frameTotal = 0.0
        let nanos = Int64(now * 1e9)
        for i in 0..<s.panels {
            let panel = bench.panel(index: Int32(i))
            let back = 1 - front[i]
            if panel.render(texture: textures[i][back], nanoTime: nanos) {
                front[i] = back
                if measuring { drawMs.append(panel.lastDrawMs); frameTotal += panel.lastDrawMs }
            }
        }
        if measuring { frameDrawMs.append(frameTotal) }

        // 2. The scene: panels in a grid (S3 replaces this with the stereo Cardboard view).
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        let cols = s.panels <= 6 ? 3 : 4
        let rows = (s.panels + cols - 1) / cols
        let cellW = 2.0 / Float(cols), cellH = 2.0 / Float(rows)
        for i in 0..<s.panels {
            let c = i % cols, r = i / cols
            var rect = SIMD4<Float>(-1 + Float(c) * cellW + 0.01, 1 - Float(r + 1) * cellH + 0.01, cellW - 0.02, cellH - 0.02)
            enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            enc.setFragmentTexture(textures[i][front[i]], index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}
