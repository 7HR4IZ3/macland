// MACLand iOS client. For now its only screen is the spike S2 bench (Compose panels in Metal);
// the headset shell replaces it in Phase 4.

import MetalKit
import SwiftUI

@main
struct MACLandApp: App {
    var body: some Scene {
        WindowGroup { S2Screen().ignoresSafeArea() }
    }
}

final class S2Status: ObservableObject {
    @Published var text = "Starting…"
}

struct S2Screen: View {
    @StateObject private var status = S2Status()

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            MetalView(status: status)
            Text(status.text)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.white)
                .padding(6)
                .background(.black.opacity(0.6))
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }
}

struct MetalView: UIViewRepresentable {
    let status: S2Status

    final class Coordinator { var renderer: S2Renderer? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.colorPixelFormat = .bgra8Unorm
        if let renderer = S2Renderer(view: view) {
            renderer.onStatus = { text in DispatchQueue.main.async { status.text = text } }
            view.delegate = renderer
            context.coordinator.renderer = renderer
        } else {
            status.text = "Metal setup failed"
        }
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
