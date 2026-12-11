// `macland-host probe`: a tiny client for checking a running host end to end (D82). It applies
// snapshots and patches to a node table, presses buttons found by label, and reports what came back.

import Foundation
import MLProtocol
import Network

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
    var log: [String] = []

    init(app: String, labels: [String], port: UInt16) { self.app = app; self.labels = labels; self.port = port }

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
            if case .windowList(let l)? = c.msg, let w = l.windows.first(where: { $0.appName.lowercased() == app || $0.bundleID.lowercased() == app }) {
                windowID = w.windowID
                var s = MLSubscribe(); s.windowID = w.windowID; s.detail = .full
                send { try out.send(control: .with { $0.subscribe = s }) }
            }
        case .snapshot(let s) where s.windowID == windowID:
            nodes = Dictionary(uniqueKeysWithValues: s.nodes.map { ($0.id, $0) }); rev = s.rev
            s.styles.forEach { styles[$0.id] = $0 }; s.fonts.forEach { fonts[$0.id] = $0 }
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
            ackedByPatch.formUnion(p.ackedSeqs)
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

    func run() -> Bool {
        conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        conn.start(queue: queue)
        receive()
        var h = MLHello(); h.protocol.major = ProtocolInfo.major; h.protocol.minor = ProtocolInfo.minor
        h.capabilities = [.textEdits, .styles]; h.deviceID = "probe"
        queue.sync { send { try out.send(control: .with { $0.hello = h }) } }
        guard wait(10, until: { !nodes.isEmpty }) else { print("no snapshot for \(app)"); return false }
        let t0 = Date()
        print(queue.sync { log.joined(separator: "\n") })
        let before = queue.sync { texts() }
        var ok = true
        for (i, label) in labels.enumerated() {
            let seq = UInt32(i + 1)
            guard let target = queue.sync(execute: { nodes.values.first { ($0.kind == .button) && ($0.label == label) } }) else {
                print("no button \"\(label)\""); ok = false; continue
            }
            var a = MLAction(); a.seq = seq; a.windowID = windowID; a.node = target.id; a.rev = queue.sync { rev }; a.type = .press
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
            let used = nodes.values.flatMap { n in (n.hasStyle ? [n.style] : []) + n.runs.map(\.style) }.filter { $0 != 0 }
            let missingFonts = styles.values.filter { fonts[$0.font] == nil }.count
            return (nodes.values.filter { $0.hasStyle && $0.style != 0 }.count, used.filter { styles[$0] == nil }.count + missingFonts, styles.count, fonts.count)
        }
        print("styles: \(styled) styled nodes, \(known) styles and \(knownFonts) fonts received, \(missing) missing")
        return ok && !changed.isEmpty && missing == 0
    }
}
