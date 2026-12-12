import AppKit
import ApplicationServices
import CoreImage
import MLHostCore
import SwiftUI

@MainActor
final class HostModel: ObservableObject {
    static let shared = HostModel()

    private(set) var host: HostCore?
    @Published var status: HostCore.Status?
    @Published var problem: String?
    @Published var accessibility = AXIsProcessTrusted()
    @Published var pairing: (link: String, qr: NSImage, until: Date)?
    @Published var now = Date()
    /// Which apps stream (saved): all of them, or only the chosen ones (bundle ID or name → name).
    @Published var streamAll = { UserDefaults.standard.register(defaults: ["streamAll": true]); return UserDefaults.standard.bool(forKey: "streamAll") }()
    @Published var chosen = UserDefaults.standard.dictionary(forKey: "chosenApps") as? [String: String] ?? [:]
    private var icons: [String: NSImage] = [:]
    private var timer: Timer?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tryStart()
    }

    /// The host needs Accessibility before it can read anything; until then it waits and asks once.
    private func tryStart() {
        guard host == nil else { return }
        accessibility = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: problem == nil] as CFDictionary)
        guard accessibility else { problem = "Needs Accessibility"; return }
        do {
            var o = HostOptions()
            if let p = ProcessInfo.processInfo.environment["MACLAND_PORT"].flatMap(UInt16.init) { o.port = p }   // testing beside another host
            o.apps = appFilter
            let h = try HostCore(options: o)
            try h.start()
            host = h
            problem = nil
        } catch {
            problem = "Can't start: \(error.localizedDescription)"
        }
    }

    private func tick() {
        now = Date()
        if host == nil { tryStart() }
        accessibility = AXIsProcessTrusted()
        status = host?.status()
        if let p = pairing, p.until < now { pairing = nil }
        renderMenuIfAsked()
    }

    /// Checking the menu without clicking the menu bar: `MACLAND_RENDER_MENU=/path.png` writes it once,
    /// three seconds after launch.
    private var rendered = false
    private(set) var rendering = false
    private func renderMenuIfAsked() {
        guard !rendered, let path = ProcessInfo.processInfo.environment["MACLAND_RENDER_MENU"], let s = status, s.connected.count > 0 || now.timeIntervalSince(started) > 8 else { return }
        rendered = true
        rendering = true
        defer { rendering = false }
        let r = ImageRenderer(content: MenuView().environmentObject(self).background(Color(nsColor: .windowBackgroundColor)))
        r.scale = 2
        if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
    }
    private let started = Date()

    var iconName: String {
        guard host != nil else { return "exclamationmark.triangle" }
        if status?.paused == true { return "pause.circle" }
        return status?.streaming == true ? "dot.radiowaves.left.and.right" : "eyeglasses"
    }

    var headline: String {
        if let problem { return problem }
        guard let s = status else { return "Starting…" }
        if s.paused { return "Paused" }
        if s.windows > 0 { return "Streaming \(s.windows) window\(s.windows == 1 ? "" : "s")" }
        return s.connected.isEmpty ? "Waiting for a headset" : "Connected"
    }

    func togglePause() {
        guard let host, let s = status else { return }
        host.setPaused(!s.paused)
        status = host.status()
    }

    /// Opens a 2-minute pairing window and shows its QR (D79).
    func pair() {
        guard let host else { return }
        let link = host.openPairing()
        guard let qr = Self.qr(link) else { return }
        pairing = (link, qr, Date().addingTimeInterval(120))
    }

    // MARK: Apps

    static func key(_ a: HostCore.AppEntry) -> String { a.bundleID.isEmpty ? a.name : a.bundleID }
    private var appFilter: Set<String>? { streamAll ? nil : Set(chosen.keys) }

    /// Apps with windows open, plus chosen ones that aren't running, so they can be unticked.
    var pickerApps: [HostCore.AppEntry] {
        var list = status?.running ?? []
        let open = Set(list.map(Self.key))
        for (k, name) in chosen where !open.contains(k) { list.append(.init(name: name, bundleID: k == name ? "" : k)) }
        return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func isExcluded(_ a: HostCore.AppEntry) -> Bool { status?.excluded.contains(a.bundleID.lowercased()) ?? false }

    func setStreamAll(_ all: Bool) {
        streamAll = all
        saveApps()
    }

    func setChosen(_ a: HostCore.AppEntry, _ on: Bool) {
        chosen[Self.key(a)] = on ? a.name : nil
        saveApps()
    }

    private func saveApps() {
        UserDefaults.standard.set(streamAll, forKey: "streamAll")
        UserDefaults.standard.set(chosen, forKey: "chosenApps")
        host?.setApps(appFilter)
    }

    func icon(_ a: HostCore.AppEntry) -> NSImage? {
        let k = Self.key(a)
        if let i = icons[k] { return i }
        guard !a.bundleID.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.bundleID) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        icons[k] = i
        return i
    }

    func remove(_ deviceID: String) {
        host?.revoke(deviceID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.status = self?.host?.status() }
    }

    func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    func quit() {
        host?.shutdown()
        NSApp.terminate(nil)
    }

    static func qr(_ text: String) -> NSImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let img = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(img, from: img.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: img.extent.width / 2, height: img.extent.height / 2))
    }
}
