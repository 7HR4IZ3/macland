// MACLand iOS client. For now it runs the spike benches: S3 (Cardboard stereo + text panels) by
// default, S2 (Compose panels in Metal) when launched with the argument "S2". The headset shell
// replaces them in Phase 4.

import MetalKit
import SwiftUI

@main
struct MACLandApp: App {
    var body: some Scene {
        WindowGroup { BenchScreen().ignoresSafeArea().statusBarHidden() }
    }
}

/// A spike renderer the screen can host.
protocol BenchRenderer: MTKViewDelegate {
    var onStatus: (String) -> Void { get set }
    func tap()
    func recenter()
    func scanViewer()
    func setViewer(_ index: Int)
}

extension BenchRenderer {
    func tap() {}
    func recenter() {}
    func scanViewer() {}
    func setViewer(_ index: Int) {}
}

final class BenchStatus: ObservableObject {
    @Published var text = "Starting…"
}

final class BenchHolder: ObservableObject {
    var renderer: BenchRenderer?
}

struct BenchScreen: View {
    @StateObject private var status = BenchStatus()
    @StateObject private var holder = BenchHolder()
    private let isS3 = !ProcessInfo.processInfo.arguments.contains("S2")

    var body: some View {
        ZStack {
            MetalView(status: status, holder: holder, isS3: isS3)
                .contentShape(Rectangle())
                .onTapGesture { holder.renderer?.tap() }
            if isS3 {
                // Cardboard-style controls on the divider between the eyes.
                VStack {
                    Menu {
                        Button("Scan viewer QR code") { holder.renderer?.scanViewer() }
                        Button("Cardboard v1 (40°)") { holder.renderer?.setViewer(1) }
                        Button("Generic wide (60°)") { holder.renderer?.setViewer(2) }
                    } label: { Image(systemName: "qrcode.viewfinder") }
                    Spacer()
                    Button { holder.renderer?.recenter() } label: { Image(systemName: "scope") }
                }
                .font(.system(size: 18))
                .foregroundStyle(.white.opacity(0.7))
                .padding(.vertical, 10)
            }
            VStack {
                Spacer()
                Text(status.text)
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.bottom, isS3 ? 2 : 6)
            }
        }
        .background(.black)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }
}

struct MetalView: UIViewRepresentable {
    let status: BenchStatus
    let holder: BenchHolder
    let isS3: Bool

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.colorPixelFormat = .bgra8Unorm
        let renderer: BenchRenderer? = isS3 ? S3Renderer(view: view) : S2Renderer(view: view)
        if var renderer {
            renderer.onStatus = { text in DispatchQueue.main.async { status.text = text } }
            view.delegate = renderer
            holder.renderer = renderer
        } else {
            status.text = "Metal setup failed"
        }
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
