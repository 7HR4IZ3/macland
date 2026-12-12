// Sessions over Network.framework (D28–D35): framing and lanes from MLProtocol, one send in flight per
// connection so the lane scheduler decides what goes next (D29, D31), patches held and merged while a
// window's snapshot is in flight (D30), ping/pong (D34), Bonjour `_macland._tcp` (D35).
//
// TLS 1.3 with the host's own certificate, which clients pin at pairing (D35, D79). A session gets
// nothing until its Hello passes the Authenticator: a paired device's signature, or the pairing
// secret from the QR. All session state lives on the server's queue; delegate calls arrive on it too.

import Foundation
import MLProtocol
import Network

public protocol ServerDelegate: AnyObject {
    /// Current window list for a new session.
    func windows(for session: Session) -> [MLWindowInfo]
    func session(_ s: Session, subscribe: MLSubscribe)
    /// A resumed subscription (D33): replay patches after `clientRev` if the host still has them, else a
    /// snapshot. `token` is the parked session it comes from.
    func session(_ s: Session, resume: MLSubscribe, clientRev: UInt32?, token: Data)
    func session(_ s: Session, resync windowID: UInt32)
    /// The session's next video frame for the window must be a keyframe (a gap, or the client asked, D138).
    func session(_ s: Session, keyframe windowID: UInt32)
    /// The delegate must answer with `s.ack(...)` (D74: immediately after performing).
    func session(_ s: Session, action: MLAction)
    func sessionClosed(_ s: Session)
    /// The session's panel budget changed (D134); `s.budget` has the new one.
    func sessionBudgetChanged(_ s: Session)
}

public final class Server {
    public let queue: DispatchQueue
    public weak var delegate: ServerDelegate?
    public let hostName: String
    /// Where sessions look up the style and font table entries that nodes reference (D15).
    public var styles = StyleLookup.none
    /// Encoded pixel patches by hash, for BlobRequests (D13, D25).
    public var blobs: (Data) -> MLBlob? = { _ in nil }
    public let identity: HostIdentity
    public let auth: Authenticator
    /// Dropped sessions that can still be resumed (D33).
    public let resume = ResumeStore()
    /// Pairing and authentication events, for the host's log and UI.
    public var onAuth: (String, MLAuthResult, String) -> Void = { _, _, _ in }
    public private(set) var sessions: [Session] = []
    private var listener: NWListener?
    let log: (String) -> Void

    public init(queue: DispatchQueue, identity: HostIdentity, auth: Authenticator,
                hostName: String = Host.current().localizedName ?? "Mac", log: @escaping (String) -> Void = { print($0) }) {
        self.queue = queue; self.identity = identity; self.auth = auth; self.hostName = hostName; self.log = log
    }

    /// Starts listening (and advertising over Bonjour unless `advertise` is false).
    public func start(port: UInt16, advertise: Bool = true) throws {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity.identity)!)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: tls, tcp: tcp)
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        if advertise { l.service = NWListener.Service(name: hostName, type: "_macland._tcp") }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { [weak self] state in
            if case .failed(let e) = state { self?.log("listener failed: \(e)") }
        }
        l.start(queue: queue)
        listener = l
    }

    public func stop() {
        listener?.cancel()
        sessions.forEach { $0.close("host stopped") }
    }

    private func accept(_ c: NWConnection) {
        let s = Session(connection: c, server: self)
        sessions.append(s)
        s.start()
    }

    func closed(_ s: Session) {
        sessions.removeAll { $0 === s }
        delegate?.sessionClosed(s)
    }

    /// Sends to every session that subscribed to the window.
    public func broadcast(patch p: MLPatch) { sessions.forEach { $0.send(patch: p) } }

    public func broadcast(control c: MLControlLane) { sessions.forEach { $0.send(control: c) } }
}

public final class Session {
    public let id = UUID()
    public let connection: NWConnection
    unowned let server: Server
    /// Subscribed windows with what the client asked for, so a resumed session gets them back (D33).
    public private(set) var subscriptions: [UInt32: MLSubscribe] = [:]
    public var subscribed: Set<UInt32> { Set(subscriptions.keys) }
    /// This session's resume token (in its Welcome), and the token it was parked under when it dropped.
    public private(set) var resumeToken = Data()
    public private(set) var parkedAs: Data?
    /// Said goodbye or wasn't accepted: nothing to resume.
    private var final = false
    public private(set) var hello: MLHello?
    /// The panel budget for this session's full-detail windows (D38, D134); nil = don't resize.
    public private(set) var budget: MLPanelBudget?
    public var remote: String { "\(connection.endpoint)" }

    private let out = LaneScheduler()
    private let reader = MessageReader()
    private var sending = false
    private var open = true
    private var lastReceive = Date()
    private var watchdog: DispatchSourceTimer?
    /// Snapshot message IDs in flight per window, and patches held until they're out (D30).
    private var inFlight: [UInt32: UInt64] = [:]
    private var held: [UInt32: MLPatch] = [:]
    private var snapshotRev: [UInt32: UInt32] = [:]
    private var tables = SessionTables()
    /// Blob message IDs in flight by hash, so a BlobCancel can drop the rest of one (D13).
    private var blobsInFlight: [Data: UInt64] = [:]
    /// Video (D138): the newest queued frame per window (replaced while it hasn't started sending),
    /// sequence numbers, and windows whose H.264 chain broke and wait for a keyframe.
    private var videoQueued: [UInt32: UInt64] = [:]
    private var videoSeq: [UInt32: UInt32] = [:]
    private var videoNeedsKey = Set<UInt32>()
    public private(set) var videoDropped = 0
    public private(set) var videoSent = 0
    /// The first codec in the client's list that the host can encode, if it asked for video.
    public var videoCodec: MLVideoCodec? {
        guard let h = hello, h.capabilities.contains(.video) else { return nil }
        return h.videoCodecs.first { [.pngTiles, .h264, .jpeg].contains($0) }
    }

    init(connection: NWConnection, server: Server) {
        self.connection = connection; self.server = server
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let e): self?.close("connection failed: \(e)")
            case .cancelled: self?.close("cancelled")
            default: break
            }
        }
        connection.start(queue: server.queue)
        receive()
        // The client pings every second (D34); 15 s of silence means it's gone.
        let t = DispatchSource.makeTimerSource(queue: server.queue)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastReceive) > 15 { self.close("no data for 15 s") }
        }
        t.resume()
        watchdog = t
        server.log("session from \(remote)")
    }

    public func close(_ reason: String) {
        guard open else { return }
        open = false
        if !final, let h = hello, !resumeToken.isEmpty {
            server.resume.park(token: resumeToken, deviceID: h.deviceID, subscriptions: subscriptions)
            parkedAs = resumeToken
        }
        watchdog?.cancel()
        connection.cancel()
        server.log("session \(remote) closed: \(reason)")
        server.closed(self)
    }

    // MARK: Receiving

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self, self.open else { return }
            if let data, !data.isEmpty {
                self.lastReceive = Date()
                do {
                    for m in try self.reader.feed([UInt8](data)) { self.handle(m) }
                } catch {
                    self.final = true   // its state can't be trusted: start fresh
                    self.close("protocol error: \(error)")
                    return
                }
            }
            if done || error != nil { self.close(error.map { "\($0)" } ?? "client closed") } else { self.receive() }
        }
    }

    private func handle(_ m: Message) {
        switch m {
        case .control(let c): control(c)
        case .action(let a):
            guard hello != nil else { return }
            server.delegate?.session(self, action: a)
        default: break   // other lanes only flow Mac → phone
        }
    }

    private func control(_ c: MLControlLane) {
        switch c.msg {
        case .hello(let h)?:
            var w = MLWelcome()
            var v = MLProtocolVersion(); v.major = ProtocolInfo.major; v.minor = ProtocolInfo.minor
            w.protocol = v
            guard h.protocol.major == ProtocolInfo.major else {
                w.updateNeeded = h.protocol.major < ProtocolInfo.major ? .client : .host
                send(control: .with { $0.welcome = w })
                return
            }
            let result = server.auth.check(h)
            w.auth = result
            server.onAuth(h.deviceID, result, remote)
            guard result == .ok || result == .paired else {
                send(control: .with { $0.welcome = w })
                var g = MLGoodbye(); g.reason = .unpaired
                send(control: .with { $0.goodbye = g })
                final = true
                server.queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.close("not authenticated: \(result)") }
                return
            }
            // Resume (D33). A session that hasn't noticed the drop yet still holds the token: it's superseded.
            var parked: ParkedSession?
            if !h.resumeToken.isEmpty {
                if let old = server.sessions.first(where: { $0 !== self && $0.resumeToken == h.resumeToken && $0.hello?.deviceID == h.deviceID }) {
                    old.close("superseded by a resumed connection")
                }
                parked = server.resume.take(token: h.resumeToken, deviceID: h.deviceID)
            }
            hello = h
            budget = h.hasPanelBudget && h.panelBudget.widthPt > 0 ? h.panelBudget : nil
            resumeToken = ResumeStore.newToken()
            w.resumeToken = resumeToken
            w.hostVersion = "0.1"
            w.sessionID = withUnsafeBytes(of: id.uuid) { Data($0) }
            w.start = parked == nil ? .new : .resumed
            w.hostTimeUs = UInt64(Date().timeIntervalSince1970 * 1e6)
            w.hostName = server.hostName
            let offered: Set<MLCapability> = [.textEdits, .styles, .pixelPatches, .imagePng, .imageJpeg]
            w.capabilities = h.capabilities.filter { offered.contains($0) }
            tables.enabled = h.capabilities.contains(.styles)
            tables.pixels = h.capabilities.contains(.pixelPatches)
            tables.lookup = server.styles
            send(control: .with { $0.welcome = w })
            var list = MLWindowList()
            list.windows = server.delegate?.windows(for: self) ?? []
            send(control: .with { $0.windowList = list })
            if let parked {
                server.log("session \(remote) resumed (\(parked.subscriptions.count) windows)")
                var revs: [UInt32: UInt32] = [:]
                for r in h.revs { revs[r.windowID] = r.rev }
                for (id, sub) in parked.subscriptions.sorted(by: { $0.key < $1.key }) {
                    subscriptions[id] = sub
                    server.delegate?.session(self, resume: sub, clientRev: revs[id], token: h.resumeToken)
                }
            }
        case .subscribe(let s)?:
            guard hello != nil else { return }
            if s.detail == .off {
                subscriptions[s.windowID] = nil; held[s.windowID] = nil; inFlight[s.windowID] = nil; tables.forget(s.windowID)
                videoQueued[s.windowID] = nil; videoNeedsKey.remove(s.windowID)
            }
            else { subscriptions[s.windowID] = s }
            server.delegate?.session(self, subscribe: s)
        case .resync(let r)?:
            if subscriptions[r.windowID] != nil { server.delegate?.session(self, resync: r.windowID) }
        case .ping(let p)?:
            let t = UInt64(Date().timeIntervalSince1970 * 1e6)
            var pong = MLPong(); pong.t0ClientUs = p.t0ClientUs; pong.t1HostRecvUs = t; pong.t2HostSendUs = t
            send(control: .with { $0.pong = pong })
        case .blobRequest(let r)?:
            guard hello != nil, tables.pixels else { return }
            for hash in r.hashes where blobsInFlight[hash] == nil {
                guard let b = server.blobs(hash) else { continue }   // gone from the store: the next frame re-adds it
                blobsInFlight[hash] = try? out.send(blob: b)
            }
            pump()
        case .blobCancel(let r)?:
            for hash in r.hashes { if let id = blobsInFlight.removeValue(forKey: hash) { _ = out.cancel(.blob, messageID: id) } }
        case .panelBudget(let b)?:
            guard hello != nil else { return }
            budget = b.widthPt > 0 ? b : nil
            server.delegate?.sessionBudgetChanged(self)
        case .keyframeRequest(let k)?:
            if subscriptions[k.windowID]?.video == true { server.delegate?.session(self, keyframe: k.windowID) }
        case .goodbye?:
            final = true
            close("client said goodbye")
        default:
            break
        }
    }

    // MARK: Sending

    public func send(control c: MLControlLane) {
        guard open else { return }
        try? out.send(control: c)
        pump()
    }

    public func ack(seq: UInt32, status: MLAckStatus, reason: String = "") {
        var a = MLAck(); a.seq = seq; a.status = status; a.reason = reason
        guard open else { return }
        try? out.send(fast: .with { $0.ack = a })
        pump()
    }

    /// A full snapshot; patches for the window wait until it's out and then follow from its revision (D30).
    public func send(snapshot snap: MLSnapshot) {
        guard open, subscriptions[snap.windowID] != nil else { return }
        var s = snap
        tables.prepare(&s)
        held[s.windowID] = nil
        snapshotRev[s.windowID] = s.rev
        if let old = inFlight[s.windowID] { _ = out.cancel(.snapshot, messageID: old) }
        inFlight[s.windowID] = try? out.send(snapshot: s)
        pump()
    }

    public func send(patch p: MLPatch) {
        guard open, subscriptions[p.windowID] != nil else { return }
        // Patches from before this session's snapshot are already in it.
        if let r = snapshotRev[p.windowID], p.rev <= r { return }
        if inFlight[p.windowID] != nil {
            if var h = held[p.windowID] {
                h.rev = p.rev; h.ops += p.ops; h.ackedSeqs += p.ackedSeqs
                held[p.windowID] = h
            } else {
                held[p.windowID] = p
            }
            return
        }
        sendNow(p)
    }

    /// Table entries are added at the moment a patch is queued, after any merging (D15).
    private func sendNow(_ patch: MLPatch) {
        var p = patch
        tables.prepare(&p)
        try? out.send(patch: p)
        pump()
    }

    /// A window's video frame (D138). Latest wins: a queued frame that hasn't started sending is replaced.
    /// For H.264 that breaks the chain, so frames are skipped until a keyframe, which is asked for.
    public func send(video frame: MLVideoFrame) {
        let windowID = frame.windowID
        guard open, subscriptions[windowID]?.video == true, frame.codec == videoCodec else { return }
        if let old = videoQueued[windowID], out.cancel(.video, messageID: old) {
            videoDropped += 1
            if frame.codec != .jpeg && !frame.keyframe { videoNeedsKey.insert(windowID) }
        }
        if videoNeedsKey.contains(windowID) {
            guard frame.keyframe else { server.delegate?.session(self, keyframe: windowID); return }
            videoNeedsKey.remove(windowID)
        }
        var f = frame
        let seq = (videoSeq[windowID] ?? 0) &+ 1
        videoSeq[windowID] = seq
        f.seq = seq
        videoQueued[windowID] = try? out.send(video: f)
        videoSent += 1
        pump()
    }

    /// One write in flight; the scheduler picks the next frames by lane priority (D29).
    private func pump() {
        guard open, !sending, !out.isEmpty else { return }
        var buf: [UInt8] = []
        while buf.count < 64 * 1024, let f = out.poll() {
            if f.lane == .blob && f.isLast, let h = blobsInFlight.first(where: { $0.value == f.messageID })?.key { blobsInFlight[h] = nil }
            if f.lane == .video && f.chunkIndex == 0, let w = videoQueued.first(where: { $0.value == f.messageID })?.key { videoQueued[w] = nil }   // started: can't be replaced now
            if f.lane == .snapshot && f.isLast, let w = inFlight.first(where: { $0.value == f.messageID })?.key {
                inFlight[w] = nil
                if let h = held.removeValue(forKey: w) { var p = h; tables.prepare(&p); try? out.send(patch: p) }
            }
            f.encode(into: &buf)
        }
        sending = true
        connection.send(content: Data(buf), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.sending = false
            if let error { self.close("send failed: \(error)"); return }
            self.pump()
        })
    }
}
