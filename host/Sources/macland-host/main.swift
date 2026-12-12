// macland-host: the host without the menu bar app, for development and headless runs.
//
//   macland-host windows                       on-screen windows (window server list, D20)
//   macland-host capture <app or window id>    read a window, then re-read every 0.5 s and print each patch
//          [--seconds N] [--dump] [--trace] [--styles] [--pixels]

import AppKit
import Foundation
import MLCapture
import MLHostCore
import MLServer
import MLProtocol

setvbuf(stdout, nil, _IOLBF, 0)   // line-buffered logs even when piped

func eprint(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

func requireAccessibility() {
    guard Permissions.accessibility(prompt: true) else {
        eprint("macland-host needs Accessibility: System Settings → Privacy & Security → Accessibility, then run again.")
        exit(2)
    }
}

func findWindow(_ query: String) -> MLWindowInfo? {
    let windows = WindowServer.windows()
    if let id = UInt32(query) { return windows.first { $0.windowID == id } }
    let q = query.lowercased()
    return windows.first { $0.appName.lowercased() == q || $0.bundleID.lowercased() == q }
        ?? windows.first { $0.appName.lowercased().contains(q) }
}

func describe(_ n: CNode, depth: Int = 0, max: Int = 400, printed: inout Int) {
    guard printed < max else { return }
    printed += 1
    var line = String(repeating: "  ", count: depth) + "#\(n.id) \(n.kind)"
    if let l = n.label { line += " \"\(l.prefix(60))\"" }
    if case .text(let t) = n.value { line += " = \"\(t.prefix(60))\"" }
    if case .on(let b) = n.value { line += " = \(b)" }
    if case .num(let v, _, _) = n.value { line += " = \(v)" }
    if !n.actions.isEmpty { line += " actions:\(n.actions.rawValue)" }
    if n.totalRows > 0 { line += " rows:\(n.totalRows)" }
    if n.style != 0 { line += " style:\(n.style)\(n.runs.isEmpty ? "" : "+\(n.runs.count) runs")" }
    print(line)
    n.children.forEach { describe($0, depth: depth + 1, max: max, printed: &printed) }
}

func opSummary(_ ops: [MLOp]) -> String {
    var c: [String: Int] = [:]
    for o in ops {
        switch o.op {
        case .insert?: c["insert", default: 0] += 1
        case .remove?: c["remove", default: 0] += 1
        case .update?: c["update", default: 0] += 1
        case .move?: c["move", default: 0] += 1
        case .textEdit?: c["text edit", default: 0] += 1
        case nil: break
        }
    }
    return c.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "windows":
    for w in WindowServer.windows() {
        print("\(w.windowID)\t\(w.appName)\t\(w.title.isEmpty ? "-" : w.title)\t\(w.bounds.w)×\(w.bounds.h)")
    }
case "capture":
    guard args.count >= 2, let info = findWindow(args[1]) else { eprint("usage: macland-host capture <app or window id> [--seconds N] [--dump]"); exit(1) }
    requireAccessibility()
    AppQueues.setTimeout()
    let seconds = args.firstIndex(of: "--seconds").flatMap { Double(args[$0 + 1]) } ?? 10
    let bounds = CGRect(x: Int(info.bounds.x), y: Int(info.bounds.y), width: Int(info.bounds.w), height: Int(info.bounds.h))
    guard let element = WindowServer.axWindow(pid: info.pid, windowID: info.windowID, bounds: bounds) else {
        eprint("no AX window for \(info.windowID) (\(info.appName))"); exit(1)
    }
    let tracker = WindowTracker(windowID: info.windowID)
    var traceOpts = ReadOptions(); traceOpts.trace = args.contains("--trace")
    let withStyles = args.contains("--styles")
    var readOpts = ReadOptions()
    if withStyles { let cache = StyleCache(); traceOpts.styles = cache; readOpts.styles = cache }
    let (tree, stats) = AXReader.read(element, options: traceOpts)
    stats.slow.prefix(30).forEach { print("  slow: \($0)") }
    _ = tracker.update(tree)
    let snapshotBytes = (try? Messages.encodeSnapshot(tracker.snapshot()!))?.count ?? 0
    print("\(info.appName) · window \(info.windowID) · \(tree.count) nodes after pruning (\(stats.elements) elements read) in \(String(format: "%.1f", stats.ms)) ms, \(stats.calls) AX calls, \(stats.errors) errors\(stats.truncated ? ", truncated" : "") · snapshot \(snapshotBytes) bytes")
    if withStyles {
        var styled = 0, runs = 0
        tree.walk { n, _ in if n.style != 0 { styled += 1 }; if !n.runs.isEmpty { runs += 1 } }
        print(String(format: "styles: %d styled text nodes (%d with runs), %d style reads in %.1f ms, %d unique styles", styled, runs, stats.styleReads, stats.styleMs, TextStyleTable.shared.count))
        // Font names, sizes and colours only (no text).
        for id in 1...max(1, UInt32(TextStyleTable.shared.count)) {
            guard let st = TextStyleTable.shared.style(id), let f = TextStyleTable.shared.font(st.font) else { continue }
            print(String(format: "  style %d: %@ (%@) %.1f pt, weight %d%@, fg #%08X%@%@", id, f.family, "\(f.generic)", st.size, st.weight,
                         st.italic ? ", italic" : "", st.fg, st.bg != 0 ? String(format: ", bg #%08X", st.bg) : "", st.deco != 0 ? ", deco \(st.deco)" : ""))
        }
    }
    if args.contains("--dump") { var printed = 0; describe(tree, printed: &printed) }
    var pixelStream: WindowStream?
    if args.contains("--pixels") {
        // Fills and patches from the window capture (D16, D25): counts and timings only.
        print("screen recording: \(WindowStream.permitted ? "on" : "off")")
        let store = BlobStore()
        let regions = PixelSampler.regions(tree)
        var frames = 0
        pixelStream = WindowStream(windowID: info.windowID, scale: 2, queue: DispatchQueue(label: "pixels"), onFrame: { image in
            frames += 1
            let t0 = DispatchTime.now().uptimeNanoseconds
            let f = PixelSampler.sample(image, regions, store: store)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            print(String(format: "frame %d: %d×%d px, %d fills, %d patches, %d blobs (%d KB), %.1f ms", frames, image.width, image.height,
                         f.values.filter { $0.fill != 0 }.count, f.values.filter { !$0.icon.isEmpty }.count, store.count, store.totalBytes / 1024, ms))
        }, onStop: { print("pixel stream stopped: \($0)") })
        pixelStream?.start()
    }
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        Thread.sleep(forTimeInterval: 0.5)
        if pixelStream != nil { continue }   // pixels only: no re-reads
        let (fresh, s) = AXReader.read(element, options: readOpts)
        if withStyles && s.styleReads > 0 { print(String(format: "         %d style reads, %.1f ms", s.styleReads, s.styleMs)) }
        switch tracker.update(fresh) {
        case .unchanged: break
        case .snapshot: print(String(format: "%6.1f ms  root changed → snapshot", s.ms))
        case .patch(let p):
            var lane = MLPatchLane(); lane.patch = p
            let bytes = (try? lane.serializedBytes() as [UInt8])?.count ?? 0
            print(String(format: "%6.1f ms  rev %d: %@ (%d bytes)", s.ms, p.rev, opSummary(p.ops), bytes))
        }
    }
case "serve":
    requireAccessibility()
    var o = HostOptions()
    if let i = args.firstIndex(of: "--port"), i + 1 < args.count, let p = UInt16(args[i + 1]) { o.port = p }
    if let i = args.firstIndex(of: "--apps"), i + 1 < args.count {
        o.apps = Set(args[i + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }
    o.advertise = !args.contains("--no-bonjour")
    o.verbose = args.contains("--verbose")
    o.pixels = !args.contains("--no-pixels")
    o.resize = !args.contains("--no-resize")
    if let i = args.firstIndex(of: "--keep-size"), i + 1 < args.count {
        o.keepSize.formUnion(args[i + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }
    let host: HostCore
    do { host = try HostCore(options: o) } catch { eprint("can't set up the host's certificate: \(error)"); exit(1) }
    do { try host.start() } catch { eprint("can't listen on port \(o.port): \(error)"); exit(1) }
    print("MACLand host · protocol \(MLHostCoreInfo.protocolVersion) · port \(o.port) · TLS\(o.apps.isEmpty ? "" : " · apps: " + o.apps.sorted().joined(separator: ", "))")
    print("windows: \(host.queue.sync { host.windows(forListing: ()) })")
    if args.contains("--pair") {
        // Pairing (D79): scan the QR with the phone, or pass the link to desktop-sim / probe --pair.
        let link = host.openPairing()
        print("Pair a device within 2 minutes:")
        print(QRCode.terminal(link) ?? "")
        print("pairing link: \(link)")
    } else if host.queue.sync(execute: { host.server.auth.devices.isEmpty }) {
        print("No paired devices yet: run with --pair to pair one.")
    }
    // Quitting gives resized windows their own size back (D76); a crash leaves frames.json for next time.
    var signalSources: [DispatchSourceSignal] = []
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { host.shutdown(); exit(0) }
        src.resume()
        signalSources.append(src)
    }
    dispatchMain()
case "devices":
    // Paired devices (D79): id, name, when paired and last seen.
    guard let id = try? HostIdentity.loadOrCreate(name: Host.current().localizedName ?? "Mac") else { eprint("no host identity"); exit(1) }
    let auth = Authenticator(fingerprint: id.fingerprint)
    if auth.devices.isEmpty { print("no paired devices") }
    let f = ISO8601DateFormatter()
    for d in auth.devices.values.sorted(by: { $0.pairedAt < $1.pairedAt }) {
        print("\(d.id)\t\(d.name)\tpaired \(f.string(from: d.pairedAt))\tlast seen \(d.lastSeen.map(f.string) ?? "never")")
    }
    print("host certificate SHA-256: \(id.fingerprint.map { String(format: "%02x", $0) }.joined())")
case "revoke":
    // Removes a paired device (or all of them); it has to pair again (D79). Restart a running host to apply.
    guard args.count >= 2, let id = try? HostIdentity.loadOrCreate(name: Host.current().localizedName ?? "Mac") else {
        eprint("usage: macland-host revoke <device id|all>"); exit(1)
    }
    let auth = Authenticator(fingerprint: id.fingerprint)
    let ids = args[1] == "all" ? Array(auth.devices.keys) : [args[1]]
    var n = 0
    for d in ids where auth.revoke(d) { n += 1 }
    print("revoked \(n) device(s)")
case "probe":
    // A minimal client (D82): connect, subscribe to one app's window, press buttons by label, and
    // check that patches bring the result. `probe <app> <label> [label…] [--port N]`
    guard args.count >= 3 else { eprint("usage: macland-host probe <app> <button label>… [--port N]"); exit(1) }
    let port = args.firstIndex(of: "--port").flatMap { UInt16(args[$0 + 1]) } ?? 7420
    let pair = args.firstIndex(of: "--pair").map { args[$0 + 1] }
    let labels = Array(args[2...]).filter { $0 != "--port" && UInt16($0) != port && $0 != "--pair" && $0 != pair }
    exit(Probe(app: args[1].lowercased(), labels: labels, port: port, pairLink: pair).run() ? 0 : 1)
default:
    eprint("usage: macland-host windows | capture <app or window id> [--seconds N] [--dump] | serve [--port 7420] [--apps A,B] [--pair] [--verbose] [--no-bonjour] [--no-pixels] | devices | revoke <id|all> | probe <app> <labels…> [--port N] [--pair LINK]")
    exit(1)
}
