// transport-bench iOS client: finds the Mac's `transport-bench server` over Bonjour, runs every
// phase (see Bench.swift), shows the log, and sends its report back to the Mac.

import SwiftUI
import UIKit

@main
struct TransportBenchApp: App {
    var body: some Scene { WindowGroup { BenchView() } }
}

final class BenchModel: ObservableObject {
    @Published var lines: [String] = []
    @Published var running = false
    private var client: BenchClient?

    func start() {
        guard !running else { return }
        running = true
        lines = []
        UIApplication.shared.isIdleTimerDisabled = true
        let c = BenchClient(device: "\(UIDevice.current.name) (\(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)) over Wi-Fi")
        c.log = { [weak self] line in DispatchQueue.main.async { self?.lines.append(line) } }
        c.onFinish = { [weak self] _ in
            DispatchQueue.main.async {
                self?.running = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
        client = c
        c.run()
    }
}

struct BenchView: View {
    @StateObject private var model = BenchModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(model.lines.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .textSelection(.enabled)
            }
            .navigationTitle("Transport bench")
            .toolbar {
                Button(model.running ? "Running…" : "Run") { model.start() }.disabled(model.running)
            }
        }
        .onAppear { model.start() }
    }
}
