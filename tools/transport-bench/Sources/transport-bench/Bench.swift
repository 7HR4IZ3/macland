// Spike S4: transport latency. TLS 1.3 over TCP (Network.framework) with the real MACLand framing
// and lane scheduler (host/Sources/MLProtocol/Framing.swift + Lanes.swift, symlinked here).
// Shared by the macOS CLI (server + loopback client) and the iOS app (client on the iPhone).
//
// Bench payloads are not protobuf: each is [kind u8][seq u32 LE][t u64 LE][padding], sized like the
// real messages (action ~16 B, ack ~13 B, patch ~200 B, snapshot chunks 16 KB). Encoding cost is
// negligible next to the network; the framing, lanes and chunking are the real ones.

import CryptoKit
import Foundation
import Network
import Security

let benchService = "_macland-bench._tcp"

func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

enum Kind: UInt8 {
    case action = 1, ack, patch, patchEcho, command, result, credit
}

struct Payload {
    var kind: Kind
    var seq: UInt32 = 0
    var t: UInt64 = 0
    var text: String = ""

    func bytes(padTo size: Int = 0) -> [UInt8] {
        var out: [UInt8] = [kind.rawValue]
        withUnsafeBytes(of: seq.littleEndian) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: t.littleEndian) { out.append(contentsOf: $0) }
        out.append(contentsOf: Array(text.utf8))
        if out.count < size { out.append(contentsOf: [UInt8](repeating: 0x5A, count: size - out.count)) }
        return out
    }

    init(kind: Kind, seq: UInt32 = 0, t: UInt64 = 0, text: String = "") {
        self.kind = kind; self.seq = seq; self.t = t; self.text = text
    }

    init?(_ b: [UInt8]) {
        guard b.count >= 13, let k = Kind(rawValue: b[0]) else { return nil }
        kind = k
        seq = b[1..<5].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) }
        t = b[5..<13].enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * $1.offset) }
        if k == .command || k == .result {
            text = String(decoding: b[13...], as: UTF8.self)   // commands and results are never padded
        }
    }
}

struct Stats {
    var samples: [Double] = []   // milliseconds
    mutating func add(_ ms: Double) { samples.append(ms) }
    func pct(_ p: Double) -> Double {
        guard !samples.isEmpty else { return .nan }
        let s = samples.sorted()
        return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
    }
    var summary: String {
        guard !samples.isEmpty else { return "no samples" }
        return String(format: "p50 %.1f · p95 %.1f · p99 %.1f · max %.1f ms (n=%d)",
                      pct(0.5), pct(0.95), pct(0.99), samples.max()!, samples.count)
    }
}

func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

func tcpOptions() -> NWProtocolTCP.Options {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    return tcp
}

/// Load modes for the snapshot stream (lane 4) during a phase.
enum LoadMode: String, CaseIterable {
    case none
    case naive      // hand up to 4 MB to Network.framework at once
    case limit64    // at most 64 KB handed over and not yet consumed by the stack
    case credit128  // at most 128 KB beyond what the client has confirmed receiving
    case creditAdaptive  // window = measured delivery rate × (min RTT + 20 ms), so at most ~20 ms of queue

    var inFlightLimit: Int { self == .naive ? 4 << 20 : 64 << 10 }
}

// MARK: - Server (Mac)

#if os(macOS)
final class BenchServer {
    let queue = DispatchQueue(label: "bench.server")
    let listener: NWListener
    let pin: String
    var log: (String) -> Void = { print($0) }
    var onReport: (String) -> Void = { _ in }
    var sessions: [ServerSession] = []

    init(port: UInt16, p12: URL, passphrase: String) throws {
        let data = try Data(contentsOf: p12)
        var items: CFArray?
        let opts = [kSecImportExportPassphrase as String: passphrase, kSecImportToMemoryOnly as String: true] as CFDictionary
        let status = SecPKCS12Import(data as CFData, opts, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
              let ref = first[kSecImportItemIdentity as String] else {
            throw NSError(domain: "bench", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "PKCS12 import failed: \(status)"])
        }
        let identity = ref as! SecIdentity
        var cert: SecCertificate?
        SecIdentityCopyCertificate(identity, &cert)
        pin = sha256Hex(SecCertificateCopyData(cert!) as Data)

        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity)!)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        let params = NWParameters(tls: tls, tcp: tcpOptions())
        params.includePeerToPeer = true
        listener = try NWListener(using: params, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        let txt = NWTXTRecord(["pin": pin])
        listener.service = NWListener.Service(name: "macland-bench", type: benchService, txtRecord: txt)
    }

    func start() {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state { self.log("listening on port \(self.listener.port?.rawValue ?? 0), pin \(self.pin.prefix(16))…") }
            if case .failed(let e) = state { self.log("listener failed: \(e)") }
        }
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            let session = ServerSession(conn, server: self)
            self.sessions.append(session)
            session.start()
        }
        listener.start(queue: queue)
    }
}

final class ServerSession {
    let conn: NWConnection
    unowned let server: BenchServer
    var queue: DispatchQueue { server.queue }
    let scheduler = LaneScheduler()
    let decoder = FrameDecoder()

    var mode = LoadMode.none
    var inFlight = 0
    var snapshotsQueued = 0
    var snapshotBytesSent = 0
    var credited = 0
    var lastCreditNs: UInt64 = 0
    var rateStartBytes = 0
    var deliveryRate = 1_000_000.0   // bytes/s, EWMA of client-confirmed snapshot bytes
    var minRTT = 0.05                // s, from patch echoes
    var windows = Stats()            // adaptive window sizes used, in KB (reported as ms field)

    /// Bytes the snapshot stream may run ahead of what the client confirmed, or nil for no limit.
    var creditWindow: Int? {
        switch mode {
        case .credit128: return 128 << 10
        case .creditAdaptive: return min(4 << 20, max(32 << 10, Int(deliveryRate * (minRTT + 0.02))))
        default: return nil
        }
    }
    var patchTimer: DispatchSourceTimer?
    var patchSeq: UInt32 = 0
    var patchRTT = Stats()
    var phaseName = ""
    static let snapshotSize = 64 << 10
    static let snapshotData: [UInt8] = (0..<snapshotSize).map { _ in UInt8.random(in: 0...255) }  // incompressible, like deflated data

    init(_ conn: NWConnection, server: BenchServer) { self.conn = conn; self.server = server }

    func start() {
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.server.log("client connected: \(self.conn.endpoint)")
            case .failed(let e): self.server.log("connection failed: \(e)"); self.stop()
            case .cancelled: self.stop()
            default: break
            }
        }
        conn.start(queue: queue)
        receive()
    }

    func stop() {
        patchTimer?.cancel(); patchTimer = nil; mode = .none
        server.sessions.removeAll { $0 === self }
    }

    func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    for f in try self.decoder.feed(Array(data)) { self.handle(f) }
                } catch { self.server.log("protocol error: \(error)"); self.conn.cancel(); return }
            }
            if done || error != nil { self.conn.cancel(); return }
            self.receive()
        }
    }

    func handle(_ f: Frame) {
        guard let p = Payload(f.payload) else { return }
        switch p.kind {
        case .action:
            scheduler.send(.fast, Payload(kind: .ack, seq: p.seq, t: p.t).bytes())
            pump()
        case .patchEcho:
            let ms = Double(nowNs() &- p.t) / 1e6
            patchRTT.add(ms)
            minRTT = min(minRTT, ms / 1000)
        case .credit:
            // Credits come in bursts, so measure the delivery rate over intervals of at least 20 ms.
            let now = nowNs(), newCredited = Int(p.t)
            if lastCreditNs == 0 { lastCreditNs = now; rateStartBytes = newCredited }
            else if now - lastCreditNs >= 20_000_000 {
                let rate = Double(newCredited - rateStartBytes) / (Double(now - lastCreditNs) / 1e9)
                deliveryRate = 0.7 * deliveryRate + 0.3 * rate
                lastCreditNs = now; rateStartBytes = newCredited
            }
            credited = newCredited
            if let w = creditWindow, mode == .creditAdaptive { windows.add(Double(w) / 1024) }
            pump()
        case .command:
            command(p.text)
        default: break
        }
    }

    func command(_ text: String) {
        let parts = text.split(separator: " ").map(String.init)
        switch parts.first {
        case "begin":   // begin <phase> <mode>
            phaseName = parts[1]
            mode = LoadMode(rawValue: parts[2]) ?? .none
            patchRTT = Stats(); patchSeq = 0; snapshotBytesSent = 0; credited = 0
            lastCreditNs = 0; rateStartBytes = 0; deliveryRate = 1_000_000; minRTT = 0.05; windows = Stats()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(33))
            t.setEventHandler { [weak self] in self?.sendPatch() }
            t.resume(); patchTimer = t
            pump()
        case "end":
            patchTimer?.cancel(); patchTimer = nil
            let loadMode = mode
            mode = .none
            let window = loadMode == .creditAdaptive ? String(format: "; adaptive window p50 %.0f KB (min RTT %.1f ms, rate %.1f Mbit/s)", windows.pct(0.5), minRTT * 1000, deliveryRate * 8 / 1e6) : ""
            let report = "\(phaseName) [\(loadMode.rawValue)] patch→echo RTT: \(patchRTT.summary); snapshot bytes queued \(snapshotBytesSent / 1024) KB\(window)"
            server.log(report)
            server.onReport(report)
            scheduler.send(.control, Payload(kind: .result, text: report).bytes())
            pump()
        case "report":  // the client's final report
            let body = parts.dropFirst().joined(separator: " ").replacingOccurrences(of: "\\n", with: "\n")
            server.log(body)
            server.onReport(body)
        default: break
        }
    }

    func sendPatch() {
        patchSeq += 1
        scheduler.send(.patch, Payload(kind: .patch, seq: patchSeq, t: nowNs()).bytes(padTo: 200))
        pump()
    }

    /// Moves frames from the lane scheduler into the connection, within the mode's limits.
    func pump() {
        while true {
            if mode != .none, snapshotsQueued < 2,
               creditWindow.map({ snapshotBytesSent - credited < $0 }) ?? true {
                scheduler.send(.snapshot, Self.snapshotData)
                snapshotsQueued += 1
                snapshotBytesSent += Self.snapshotSize
            }
            guard inFlight < mode.inFlightLimit, let f = scheduler.poll() else { return }
            if f.lane == .snapshot && f.isLast { snapshotsQueued -= 1 }
            let bytes = f.encoded()
            inFlight += bytes.count
            conn.send(content: Data(bytes), completion: .contentProcessed { [weak self] _ in
                guard let self else { return }
                self.inFlight -= bytes.count
                self.pump()
            })
        }
    }
}
#endif

// MARK: - Client (iPhone or Mac)

final class BenchClient {
    let queue = DispatchQueue(label: "bench.client")
    var log: (String) -> Void = { print($0) }
    var onFinish: (String) -> Void = { _ in }

    var conn: NWConnection?
    let decoder = FrameDecoder()
    let reassembler = Reassembler()
    var actionSent: [UInt32: UInt64] = [:]
    var actionRTT = Stats()
    var actionSeq: UInt32 = 0
    var snapshotBytes = 0
    var lastSnapshotNs: UInt64 = 0
    var phaseResult: String?
    var report: [String] = []
    var handshakes = Stats()
    let device: String

    init(device: String) { self.device = device }

    // Connection setup

    func params(pin: String?) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let t = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(t) as? [SecCertificate])?.first else { return complete(false) }
            let hash = sha256Hex(SecCertificateCopyData(leaf) as Data)
            complete(pin == nil || hash == pin)
        }, queue)
        let p = NWParameters(tls: tls, tcp: tcpOptions())
        p.includePeerToPeer = ProcessInfo.processInfo.environment["BENCH_P2P"] != nil
        return p
    }

    /// Finds the server via Bonjour (or uses host/port), then runs every phase.
    func run(host: String? = nil, port: UInt16? = nil) {
        if let host, let port {
            start(endpoint: .hostPort(host: .init(host), port: .init(rawValue: port)!), pin: nil)
            return
        }
        log("browsing for \(benchService)…")
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: benchService, domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, let r = results.first else { return }
            browser.cancel()
            var pin: String?
            if case .bonjour(let txt) = r.metadata { pin = txt["pin"] }
            self.log("found \(r.endpoint), pin \(pin?.prefix(16) ?? "none")…")
            self.start(endpoint: r.endpoint, pin: pin)
        }
        browser.stateUpdateHandler = { [weak self] s in if case .failed(let e) = s { self?.log("browse failed: \(e)") } }
        browser.start(queue: queue)
    }

    func connect(_ endpoint: NWEndpoint, pin: String?, ready: @escaping (NWConnection, Double) -> Void) {
        let c = NWConnection(to: endpoint, using: params(pin: pin))
        let t0 = nowNs()
        var done = false
        c.stateUpdateHandler = { [weak self] s in
            switch s {
            case .ready where !done: done = true; ready(c, Double(nowNs() - t0) / 1e6)
            case .failed(let e): self?.log("connection failed: \(e)")
            case .waiting(let e): self?.log("waiting: \(e)")
            case .preparing: self?.log("preparing")
            default: break
            }
        }
        c.start(queue: queue)
    }

    func start(endpoint: NWEndpoint, pin: String?) {
        // 6 handshakes (TCP + TLS 1.3 to ready); the last connection stays open for the phases.
        func attempt(_ n: Int) {
            connect(endpoint, pin: pin) { [weak self] c, ms in
                guard let self else { return }
                self.handshakes.add(ms)
                if n < 5 { c.cancel(); attempt(n + 1); return }
                self.conn = c
                self.log(String(format: "connected; handshake %.1f ms", ms))
                if let path = c.currentPath, let iface = path.availableInterfaces.first {
                    self.report.append("- Path: \(iface.type) (\(iface.name)); \(c.endpoint)")
                }
                self.receive()
                self.runPhases()
            }
        }
        attempt(0)
    }

    func send(_ lane: Lane, _ p: Payload, pad: Int = 0) {
        conn?.send(content: Data(Frame(lane: lane, payload: p.bytes(padTo: pad)).encoded()), completion: .idempotent)
    }

    func receive() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    for f in try self.decoder.feed(Array(data)) { try self.handle(f) }
                } catch { self.log("protocol error: \(error)"); self.conn?.cancel(); return }
            }
            if done || error != nil { self.log("disconnected"); return }
            self.receive()
        }
    }

    func handle(_ f: Frame) throws {
        if f.lane == .snapshot {
            snapshotBytes += f.payload.count
            lastSnapshotNs = nowNs()
            _ = try reassembler.accept(f)
            send(.control, Payload(kind: .credit, t: UInt64(snapshotBytes)))   // credit per 16 KB chunk
            return
        }
        guard let p = Payload(f.payload) else { return }
        switch p.kind {
        case .ack:
            if let t = actionSent.removeValue(forKey: p.seq) { actionRTT.add(Double(nowNs() - t) / 1e6) }
        case .patch:
            send(.control, Payload(kind: .patchEcho, seq: p.seq, t: p.t))
        case .result:
            phaseResult = p.text
        default: break
        }
    }

    // Phases

    // Worst mode last: its multi-megabyte backlog takes a long time to drain on a slow link.
    let phases: [(String, LoadMode)] = [("idle", .none), ("load-adaptive", .creditAdaptive), ("load-credit128", .credit128),
                                        ("load-limit64", .limit64), ("load-naive", .naive)]

    func runPhases() {
        report.insert(contentsOf: [
            "### Transport bench: \(device)", "",
            "- Captured: \(ISO8601DateFormatter().string(from: Date()))",
            "- TLS 1.3 over TCP, TCP_NODELAY, Network.framework; real MACLand framing + lane scheduler; snapshots 64 KB in 16 KB chunks",
        ], at: 0)
        report.append("- Handshake (TCP + TLS to ready, 6 connections): \(handshakes.summary)")
        report.append("")
        report.append("| Phase | Load | Action → ack | Patch → echo | Snapshot throughput |")
        report.append("| --- | --- | --- | --- | --- |")
        runPhase(0)
    }

    func runPhase(_ i: Int) {
        guard i < phases.count else { return finish() }
        let (name, mode) = phases[i]
        log("phase \(name) …")
        actionRTT = Stats(); actionSent = [:]; phaseResult = nil
        snapshotBytes = 0
        send(.control, Payload(kind: .command, text: "begin \(name) \(mode.rawValue)"))
        let start = nowNs()
        let count = 300
        // let any load ramp up for 1 s, then 300 actions at 50 Hz (6 s)
        for n in 0..<count {
            queue.asyncAfter(deadline: .now() + 1.0 + Double(n) * 0.02) { [weak self] in
                guard let self else { return }
                self.actionSeq += 1
                self.actionSent[self.actionSeq] = nowNs()
                self.send(.action, Payload(kind: .action, seq: self.actionSeq, t: 0), pad: 16)
            }
        }
        queue.asyncAfter(deadline: .now() + 1.0 + Double(count) * 0.02 + 0.5) { [weak self] in
            guard let self else { return }
            let seconds = Double(nowNs() - start) / 1e9
            let mbps = Double(self.snapshotBytes) * 8 / seconds / 1e6
            self.send(.control, Payload(kind: .command, text: "end"))
            self.waitForResult { result in
                var patch = result.components(separatedBy: "RTT: ").dropFirst().first?.components(separatedBy: ";").first ?? "?"
                if let w = result.components(separatedBy: "adaptive window ").dropFirst().first { patch += "; window \(w)" }
                let lost = self.actionSent.count
                let thr = mode == .none ? "n/a" : String(format: "%.0f Mbit/s", mbps)
                self.report.append("| \(name) | \(mode.rawValue) | \(self.actionRTT.summary)\(lost > 0 ? ", \(lost) unanswered" : "") | \(patch) | \(thr) |")
                self.log("  action→ack \(self.actionRTT.summary); patch \(patch); \(thr)")
                // let the snapshot stream drain completely before the next phase
                self.waitForQuiet { self.runPhase(i + 1) }
            }
        }
    }

    /// Waits until no snapshot bytes have arrived for 1.5 s (at most 3 minutes).
    func waitForQuiet(_ then: @escaping () -> Void, tries: Int = 0) {
        if tries > 1800 || nowNs() - lastSnapshotNs > 1_500_000_000 { return then() }
        if tries == 20 { log("  draining the snapshot backlog…") }
        queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.waitForQuiet(then, tries: tries + 1) }
    }

    func waitForResult(_ then: @escaping (String) -> Void, tries: Int = 0) {
        if let r = phaseResult { return then(r) }
        if tries > 300 { return then("no result") }
        queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.waitForResult(then, tries: tries + 1) }
    }

    func finish() {
        let text = report.joined(separator: "\n")
        log(text)
        send(.control, Payload(kind: .command, text: "report " + text.replacingOccurrences(of: "\n", with: "\\n")))
        queue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.conn?.cancel()
            self?.onFinish(text)
        }
    }
}
