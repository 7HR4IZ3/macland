// `macland-host probe`: a tiny client for checking a running host end to end (D82). It applies
// snapshots and patches to a node table, presses buttons found by label, and reports what came back.

import CryptoKit
import Foundation
import ImageIO
import MLProtocol
import MLServer
import Network

/// The probe as a paired device (D79): its key and the host's pinned fingerprint, in
/// ~/Library/Application Support/MACLand/probe.json (0600).
struct ProbeCredentials: Codable {
    var deviceID: String
    var privateKey: Data      // P-256 raw
    var fingerprint: Data
    static let file = SupportFiles.directory.appendingPathComponent("probe.json")
    static func load() -> ProbeCredentials? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ProbeCredentials.self, from: $0) } }
    func save() throws { try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.file.path) }
}

final class Probe {
    let app: String, labels: [String], port: UInt16
    let queue = DispatchQueue(label: "probe")
    let out = LaneScheduler()
    let reader = MessageReader()
    var conn: NWConnection!
    var windowID: UInt32 = 0
    var nodes: [UInt32: MLNode] = [:]
    var rev: UInt32 = 0
    var acks: [UInt32: MLAckStatus] = [:]
    var ackedByPatch = Set<UInt32>()
    var patches = 0
    var styles: [UInt32: MLStyle] = [:]
    var fonts: [UInt32: MLFont] = [:]
    var requested = Set<Data>()
    var blobs: [Data: MLBlob] = [:]
    var log: [String] = []
    var auth: MLAuthResult?
    let pairLink: String?

    init(app: String, labels: [String], port: UInt16, pairLink: String?) {
        self.app = app; self.labels = labels; self.port = port; self.pairLink = pairLink
    }

    /// TLS 1.3 that accepts only the certificate with the pinned fingerprint (D35).
    static func tls(pinning fingerprint: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let t = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(t) as? [SecCertificate])?.first else { return complete(false) }
            complete(Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)) == fingerprint)
        }, DispatchQueue(label: "probe.tls"))
        let tcp = NWProtocolTCP.Options(); tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }

    func send(_ fill: () throws -> Void) {
        try? fill()
        let bytes = out.drain()
        conn.send(content: Data(bytes), completion: .idempotent)
    }

    func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, done, _ in
            if let data { for m in (try? reader.feed([UInt8](data))) ?? [] { handle(m) } }
            if !done { receive() }
        }
    }

    func handle(_ m: Message) {
        switch m {
        case .control(let c):
            if case .welcome(let w)? = c.msg { auth = w.auth }
            if case .windowList(let l)? = c.msg, let w = l.windows.first(where: { $0.appName.lowercased() == app || $0.bundleID.lowercased() == app }) {
                windowID = w.windowID
                var s = MLSubscribe(); s.windowID = w.windowID; s.detail = .full
                send { try out.send(control: .with { $0.subscribe = s }) }
            }
        case .snapshot(let s) where s.windowID == windowID:
            nodes = Dictionary(uniqueKeysWithValues: s.nodes.map { ($0.id, $0) }); rev = s.rev
            s.styles.forEach { styles[$0.id] = $0 }; s.fonts.forEach { fonts[$0.id] = $0 }
            requestBlobs()
            log.append("snapshot rev \(s.rev): \(s.nodes.count) nodes")
        case .patch(let p) where p.windowID == windowID:
            guard p.baseRev == rev else { log.append("patch base \(p.baseRev) ≠ rev \(rev)"); return }
            p.styles.forEach { styles[$0.id] = $0 }; p.fonts.forEach { fonts[$0.id] = $0 }
            for op in p.ops {
                switch op.op {
                case .insert(let i)?: nodes[i.node.id] = i.node
                case .remove(let id)?: nodes[id] = nil
                case .update(let u)?:
                    if var n = nodes[u.id] { if u.value != nil { n.value = nil }; if !u.runs.isEmpty { n.runs = [] }; try? n.merge(serializedBytes: try u.serializedBytes() as [UInt8]); nodes[u.id] = n }
                case .textEdit(let t)?:
                    if var n = nodes[t.id], case .text(let old)? = n.value {
                        var units = Array(old.utf16); let o = Int(t.edit.offset)
                        units.replaceSubrange(o..<o + Int(t.edit.deleteCount), with: Array(t.edit.insert.utf16))
                        n.value = .text(String(decoding: units, as: UTF16.self)); nodes[t.id] = n
                    }
                default: break
                }
            }
            rev = p.rev; patches += 1
            requestBlobs()
            ackedByPatch.formUnion(p.ackedSeqs)
        case .blob(let b):
            blobs[b.hash] = b
        case .fast(let f):
            if case .ack(let a)? = f.msg { acks[a.seq] = a.status }
        default: break
        }
    }

    /// Texts shown in the window (static text values), for a before/after comparison.
    func texts() -> [String] {
        nodes.values.filter { $0.kind == .text || $0.kind == .textField }.compactMap { n -> String? in
            if case .text(let t)? = n.value { return t }
            return n.hasLabel ? n.label : nil
        }.sorted()
    }

    func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if queue.sync(execute: done) { return true }; Thread.sleep(forTimeInterval: 0.02) }
        return false
    }

    /// Asks for every patch the window uses that hasn't been asked for (D13).
    func requestBlobs() {
        let missing = Set(nodes.values.filter { $0.hasIconHash }.map(\.iconHash)).subtracting(requested)
        guard !missing.isEmpty else { return }
        requested.formUnion(missing)
        var r = MLBlobRequest(); r.hashes = Array(missing)
        send { try out.send(control: .with { $0.blobRequest = r }) }
    }

    func run() -> Bool {
        var h = MLHello(); h.protocol.major = ProtocolInfo.major; h.protocol.minor = ProtocolInfo.minor
        h.capabilities = [.textEdits, .styles, .pixelPatches, .imagePng, .imageJpeg]
        let creds: ProbeCredentials
        if let link = pairLink {
            // Pairing (D79): a new device key; the secret proves this device scanned the QR.
            guard let l = PairingLink.parse(link) else { print("not a pairing link"); return false }
            let key = P256.Signing.PrivateKey()
            creds = ProbeCredentials(deviceID: "probe-" + UUID().uuidString.prefix(8).lowercased(), privateKey: key.rawRepresentation, fingerprint: l.fingerprint)
            var p = MLPairing(); p.secret = l.secret; p.publicKey = key.publicKey.x963Representation; p.deviceName = "macland-host probe"
            h.pair = p
        } else {
            guard let c = ProbeCredentials.load(), let key = try? P256.Signing.PrivateKey(rawRepresentation: c.privateKey) else {
                print("not paired: run `macland-host serve --pair` and pass its link with --pair"); return false
            }
            creds = c
            h.authTimeMs = UInt64(Date().timeIntervalSince1970 * 1000)
            let msg = DeviceAuth.message(fingerprint: c.fingerprint, deviceID: c.deviceID, timeMs: h.authTimeMs)
            h.authSignature = (try? key.signature(for: msg).derRepresentation) ?? Data()
        }
        h.deviceID = creds.deviceID
        conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: Self.tls(pinning: creds.fingerprint))
        conn.start(queue: queue)
        receive()
        queue.sync { send { try out.send(control: .with { $0.hello = h }) } }
        guard wait(5, until: { auth != nil }) else { print("no welcome (TLS failed or certificate doesn't match the pin)"); return false }
        let result = queue.sync { auth! }
        print("auth: \(result)")
        guard result == .ok || result == .paired else { return false }
        if result == .paired { try? creds.save() }
        guard wait(10, until: { !nodes.isEmpty }) else { print("no snapshot for \(app)"); return false }
        let t0 = Date()
        print(queue.sync { log.joined(separator: "\n") })
        let before = queue.sync { texts() }
        var ok = true
        for (i, label) in labels.enumerated() {
            let seq = UInt32(i + 1)
            var a = MLAction(); a.seq = seq; a.windowID = windowID; a.rev = queue.sync { rev }
            let target: MLNode
            if label.hasPrefix("@") {
                // "@x,y": a pointer click at that window point (pixel mode, D138), on the window node.
                let xy = label.dropFirst().split(separator: ",").compactMap { Float($0) }
                guard xy.count == 2, let w = queue.sync(execute: { nodes.values.first { $0.kind == .window } }) else { print("bad point \(label)"); ok = false; continue }
                target = w
                a.type = .pointer
                a.pointer = .with { $0.x = xy[0]; $0.y = xy[1]; $0.phase = .click }
            } else if label.hasPrefix("keys:") {
                // "keys:TEXT": keystrokes to whatever has focus in the window (typing after a pointer click).
                guard let w = queue.sync(execute: { nodes.values.first { $0.kind == .window } }) else { ok = false; continue }
                target = w
                a.type = .typeText
                a.text = String(label.dropFirst(5))
            } else {
                guard let t = queue.sync(execute: { nodes.values.first { ($0.kind == .button) && ($0.label == label) } }) else {
                    print("no button \"\(label)\""); ok = false; continue
                }
                target = t
                a.type = .press
            }
            a.node = target.id
            let sent = Date()
            queue.sync { send { try out.send(action: a) } }
            let acked = wait(2, until: { acks[seq] != nil })
            let ackMs = Date().timeIntervalSince(sent) * 1000
            let confirmed = wait(2, until: { ackedByPatch.contains(seq) })
            let confirmMs = Date().timeIntervalSince(sent) * 1000
            let status = queue.sync { acks[seq].map { "\($0)" } ?? "none" }
            print(String(format: "press \"%@\" (#%d): ack %@ in %.0f ms, confirmed by a patch %@ %.0f ms", label, target.id, status, ackMs,
                         confirmed ? "in" : "NOT within", confirmMs))
            if !acked || !confirmed || queue.sync(execute: { acks[seq] }) != .ok { ok = false }
        }
        Thread.sleep(forTimeInterval: 0.6)
        let after = queue.sync { texts() }
        let changed = Set(after).subtracting(before)
        print("display text now: \(changed.sorted().joined(separator: " | ").prefix(120)) · \(queue.sync { patches }) patches in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        // Styles (D15, D19) follow the structure in the next read: every style a node uses must have
        // reached the client before it.
        _ = wait(5, until: { nodes.values.contains { $0.hasStyle } })
        let (styled, missing, known, knownFonts) = queue.sync { () -> (Int, Int, Int, Int) in
            var used: [UInt32] = []
            for n in nodes.values {
                if n.hasStyle && n.style != 0 { used.append(n.style) }
                for r in n.runs where r.style != 0 { used.append(r.style) }
            }
            let missingFonts = styles.values.filter { fonts[$0.font] == nil }.count
            return (nodes.values.filter { $0.hasStyle && $0.style != 0 }.count, used.filter { styles[$0] == nil }.count + missingFonts, styles.count, fonts.count)
        }
        print("styles: \(styled) styled nodes, \(known) styles and \(knownFonts) fonts received, \(missing) missing")
        // Pixels (D16, D25): fills, and every patch a node uses arrives as a decodable image.
        _ = wait(10, until: { nodes.values.contains { $0.hasFill } && Set(nodes.values.filter(\.hasIconHash).map(\.iconHash)).isSubset(of: Set(blobs.keys)) })
        let (fills, icons, got, bad, bytes) = queue.sync { () -> (Int, Int, Int, Int, Int) in
            let used = Set(nodes.values.filter(\.hasIconHash).map(\.iconHash))
            let decoded = used.compactMap { blobs[$0] }.filter { b in
                guard let src = CGImageSourceCreateWithData(b.data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return false }
                return img.width == Int(b.width) && img.height == Int(b.height)
            }
            return (nodes.values.filter(\.hasFill).count, used.count, used.filter { blobs[$0] != nil }.count,
                    used.filter { blobs[$0] != nil }.count - decoded.count, used.compactMap { blobs[$0]?.data.count }.reduce(0, +))
        }
        print("pixels: \(fills) fills, \(icons) patches used, \(got) received (\(bytes / 1024) KB), \(bad) undecodable")
        return ok && !changed.isEmpty && missing == 0 && bad == 0 && got == icons
    }
}
