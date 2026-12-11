// The host: window list, subscriptions, capture scheduling and actions, wired to the server (D101).
//
// Threads: everything here runs on `queue` (the server's queue too). AX work goes to the app's serial
// queue (D21, D74) and comes back to `queue` with the result.
//
// When a subscribed window is read (D22):
//   - when it's first subscribed,
//   - after an AX notification from its app: only the named element's node is re-read and spliced in
//     (coalesced: at most one read in flight plus one pending; a full read when that's simpler),
//   - 0 / 150 / 500 ms after an action on it returns (after-action checks; S1: Notes applies a
//     selection before the call returns, so the first check is immediate), and
//   - once a second otherwise (slow background check).
// Actions jump ahead (D74): a read stops between elements when an action is waiting for its app, and
// is thrown away; the action's after-action checks read again.
// A read becomes a patch for every subscriber (D11). Seqs of performed actions ride on the next patch;
// if no patch has carried them 350 ms after the action, an empty patch does, because the client rolls
// its prediction back ~500 ms after the ack (D32). Later changes still arrive as normal patches.

import AppKit
import ApplicationServices
import Foundation
import MLCapture
import MLProtocol
import MLRouter
import MLServer

public struct HostOptions {
    public var port: UInt16 = 7420
    public var advertise = true
    /// Only these apps' windows are listed (names or bundle IDs, lowercase); empty = all.
    public var apps: Set<String> = []
    /// Never streamed (D27): listed as excluded placeholders.
    public var excluded: Set<String> = ["com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7"]
    public var backgroundCheck: TimeInterval = 1.0
    /// Fills and pixel patches from a low-res capture of each full-detail window (D16, D25). Needs
    /// Screen Recording; without it windows still stream, with default colours and no icons.
    public var pixels = true
    public var verbose = false
    public init() {}
}

public final class HostCore: ServerDelegate {
    public let queue = DispatchQueue(label: "dev.macland.host", qos: .userInitiated)
    public let server: Server
    let options: HostOptions
    let appQueues = AppQueues()
    var observers: AppObservers!
    var windows: [UInt32: MLWindowInfo] = [:]
    var order: [UInt32] = []
    var captures: [UInt32: Capture] = [:]
    var timers: [DispatchSourceTimer] = []
    public let blobs = BlobStore()
    var pixelsAllowed = false

    /// One subscribed window.
    final class Capture {
        let info: MLWindowInfo
        let tracker: WindowTracker
        var element: AXUIElement?
        var subscribers: [Session] = []
        var reading = false
        var readAgain = false
        var pendingAcks: [UInt32] = []
        var lastRead = Date.distantPast
        var lastMs: Double = 0
        var droppedReads = 0
        /// Elements named by notifications since the last read, and whether the next read must be full.
        var dirty = Set<ElementRef>()
        var needFull = true
        /// Text styles (D15, D19): read from the second read on, so structure arrives first; cached
        /// per element until its text changes.
        let styles = StyleCache()
        /// Pixels (D25): the stream, the clients' resolutions, and what the sampler works from.
        var stream: WindowStream?
        var pixelsPerPoint: [ObjectIdentifier: Float] = [:]
        let pixelQueue: DispatchQueue
        let pixels = PixelState()
        /// Resume (D33): tokens of dropped sessions that had this window (until they expire), and the
        /// last few seconds of patches, which a resumed client gets instead of a snapshot.
        var parked: [Data: Date] = [:]
        var recent = PatchRing()
        var idle: Bool { subscribers.isEmpty && parked.isEmpty }

        /// Sends a patch to the subscribers and keeps it for resumes.
        func publish(_ p: MLPatch) {
            recent.append(p)
            subscribers.forEach { $0.send(patch: p) }
        }

        init(info: MLWindowInfo) {
            self.info = info; tracker = WindowTracker(windowID: info.windowID)
            pixelQueue = DispatchQueue(label: "dev.macland.pixels.\(info.windowID)", qos: .utility)
        }
        deinit { stream?.stop() }

        /// The highest resolution any subscriber asked for, within 0.5–2 pixels per point (1 if unset).
        var scale: CGFloat {
            let v = pixelsPerPoint.values.filter { $0 > 0 }.max() ?? 1
            return CGFloat(min(2, max(0.5, v)))
        }
    }

    /// The sampler's inputs, shared between the host queue (regions) and the pixel queue (frames).
    final class PixelState: @unchecked Sendable {
        private let lock = NSLock()
        private var _regions: [PixelRegion] = []
        private var _frame: PixelImage?
        var regions: [PixelRegion] { get { lock.lock(); defer { lock.unlock() }; return _regions } set { lock.lock(); _regions = newValue; lock.unlock() } }
        var frame: PixelImage? { get { lock.lock(); defer { lock.unlock() }; return _frame } set { lock.lock(); _frame = newValue; lock.unlock() } }
    }

    /// Makes or loads the host's TLS identity and paired-devices list (D35, D79).
    public init(options: HostOptions = HostOptions()) throws {
        self.options = options
        let name = Host.current().localizedName ?? "Mac"
        let identity = try HostIdentity.loadOrCreate(name: name)
        server = Server(queue: queue, identity: identity, auth: Authenticator(fingerprint: identity.fingerprint), hostName: name)
        server.delegate = self
        server.onAuth = { [weak self] device, result, remote in
            // Device IDs only: names can be personal.
            self?.log("device \(device.prefix(12)) from \(remote): \(result)")
        }
        server.styles = StyleLookup(style: { TextStyleTable.shared.style($0) }, font: { TextStyleTable.shared.font($0) })
        server.blobs = { [blobs] in blobs.get($0) }
        observers = AppObservers { [weak self] pid, element, name in self?.queue.async { self?.appChanged(pid, element, name) } }
    }

    /// Opens a pairing window (~2 minutes) and returns the pairing QR's link (D79).
    public func openPairing(seconds: TimeInterval = 120) -> String {
        queue.sync {
            let secret = server.auth.openPairing(seconds: seconds)
            return PairingLink.make(hostName: server.hostName, addresses: PairingLink.localAddresses(), port: options.port,
                                    fingerprint: server.identity.fingerprint, secret: secret)
        }
    }

    public func start() throws {
        AppQueues.setTimeout()
        if options.pixels {
            pixelsAllowed = WindowStream.permitted || WindowStream.requestPermission()
            if !pixelsAllowed { log("Screen Recording is off: windows stream without sampled colours and icons (System Settings → Privacy & Security → Screen Recording)") }
        }
        try server.start(port: options.port, advertise: options.advertise)
        queue.sync { refreshWindows() }
        every(1.0) { [weak self] in self?.refreshWindows(); self?.expireParked() }
        every(options.backgroundCheck) { [weak self] in self?.backgroundCheck() }
    }

    private func every(_ seconds: TimeInterval, _ body: @escaping () -> Void) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + seconds, repeating: seconds)
        t.setEventHandler(handler: body)
        t.resume()
        timers.append(t)
    }

    func log(_ s: String) { print(s) }

    // MARK: Window list (D20)

    func allowed(_ w: MLWindowInfo) -> Bool {
        options.apps.isEmpty || options.apps.contains(w.appName.lowercased()) || options.apps.contains(w.bundleID.lowercased())
    }

    func refreshWindows() {
        var fresh: [UInt32: MLWindowInfo] = [:]
        var freshOrder: [UInt32] = []
        for var w in WindowServer.windows() where allowed(w) {
            w.excluded = options.excluded.contains(w.bundleID.lowercased())
            if w.title.isEmpty, let old = windows[w.windowID] { w.title = old.title }   // keep the AX title
            fresh[w.windowID] = w
            freshOrder.append(w.windowID)
        }
        let removed = order.filter { fresh[$0] == nil }
        let changed = freshOrder.compactMap { id -> MLWindowInfo? in
            guard let w = fresh[id] else { return nil }
            return windows[id] == w ? nil : w
        }
        windows = fresh
        order = freshOrder
        for id in removed { captures.removeValue(forKey: id) }
        if !removed.isEmpty || !changed.isEmpty {
            var d = MLWindowDelta()
            d.addedOrChanged = changed
            d.removed = removed
            server.broadcast(control: .with { $0.windowDelta = d })
        }
    }

    // MARK: ServerDelegate

    public func windows(for session: Session) -> [MLWindowInfo] { order.compactMap { windows[$0] } }

    /// "id app" for each listed window, for logs (no titles: they can be personal).
    public func windows(forListing: Void) -> String { order.compactMap { windows[$0] }.map { "\($0.windowID) \($0.appName)" }.joined(separator: ", ") }

    public func session(_ s: Session, subscribe sub: MLSubscribe) {
        let windowID = sub.windowID
        if sub.detail == .off {
            captures[windowID]?.subscribers.removeAll { $0 === s }
            captures[windowID]?.pixelsPerPoint[ObjectIdentifier(s)] = nil
            if captures[windowID]?.idle == true { captures[windowID] = nil }
            return
        }
        guard let info = windows[windowID], !info.excluded else { return }
        if options.verbose { log("window \(windowID): subscribed (\(sub.detail))") }
        let c = captures[windowID] ?? Capture(info: info)
        captures[windowID] = c
        if !c.subscribers.contains(where: { $0 === s }) { c.subscribers.append(s) }
        c.pixelsPerPoint[ObjectIdentifier(s)] = sub.pixelsPerPoint
        observers.watch(info.pid)
        if let snap = c.tracker.snapshot() { s.send(snapshot: snap) } else { read(windowID) }
        startPixels(c)
    }

    public func session(_ s: Session, resync windowID: UInt32) {
        if let snap = captures[windowID]?.tracker.snapshot() { s.send(snapshot: snap) }
    }

    /// A dropped session that can be resumed keeps its windows captured (D33), so revisions carry on.
    public func sessionClosed(_ s: Session) {
        let until = Date().addingTimeInterval(ResumeStore.lifetime)
        for (id, c) in captures where c.subscribers.contains(where: { $0 === s }) {
            c.subscribers.removeAll { $0 === s }
            c.pixelsPerPoint[ObjectIdentifier(s)] = nil
            if let token = s.parkedAs { c.parked[token] = until }
            if c.idle { captures[id] = nil }
        }
    }

    public func session(_ s: Session, resume sub: MLSubscribe, clientRev: UInt32?, token: Data) {
        let windowID = sub.windowID
        guard let c = captures[windowID] else {   // no longer captured: a snapshot
            if options.verbose { log("window \(windowID): resumed, but no longer captured") }
            session(s, subscribe: sub); return
        }
        c.parked[token] = nil
        guard windows[windowID]?.excluded == false else { if c.idle { captures[windowID] = nil }; return }
        if !c.subscribers.contains(where: { $0 === s }) { c.subscribers.append(s) }
        c.pixelsPerPoint[ObjectIdentifier(s)] = sub.pixelsPerPoint
        if let rev = clientRev, let patches = c.recent.patches(from: rev, to: c.tracker.rev) {
            patches.forEach { s.send(patch: $0) }
            if options.verbose { log("window \(windowID): resumed at rev \(rev), \(patches.count) patches replayed") }
        } else if let snap = c.tracker.snapshot() {
            s.send(snapshot: snap)
            if options.verbose { log("window \(windowID): resumed with a snapshot (gap not covered)") }
        } else {
            read(windowID)
        }
        startPixels(c)
    }

    /// Forgets dropped sessions after ResumeStore.lifetime, and the windows only they kept captured.
    func expireParked(now: Date = Date()) {
        server.resume.expire(now: now)
        for (id, c) in captures where !c.parked.isEmpty {
            c.parked = c.parked.filter { $0.value > now }
            if c.idle { captures[id] = nil }
        }
    }

    public func session(_ s: Session, action a: MLAction) {
        guard let c = captures[a.windowID], let pid = Optional(c.info.pid) else {
            s.ack(seq: a.seq, status: .targetGone, reason: "window not captured"); return
        }
        guard let node = c.tracker[a.node] ?? (a.node == 0 ? c.tracker.tree : nil) else {
            s.ack(seq: a.seq, status: .targetGone, reason: "no node \(a.node)"); return   // never guess (D70)
        }
        let window = c.element
        let queues = appQueues
        queues.actionQueued(pid)
        queues.queue(pid).async { [weak self] in
            queues.actionStarted(pid)
            let t0 = DispatchTime.now().uptimeNanoseconds
            let r = Router.perform(a, on: node, window: window)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            self?.queue.async {
                guard let self else { return }
                s.ack(seq: a.seq, status: r.status, reason: r.reason)
                if self.options.verbose { self.log(String(format: "action %d %@ on #%d → %@ (%.1f ms)", a.seq, "\(a.type)", a.node, "\(r.status)", ms)) }
                guard r.status == .ok, let c = self.captures[a.windowID] else { return }
                c.pendingAcks.append(a.seq)
                // After-action checks (D22), and the acks' deadline.
                for delay in [0.0, 0.15, 0.5] {
                    self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.read(a.windowID) }
                }
                self.queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.flushAcks(a.windowID, seq: a.seq) }
            }
        }
    }

    // MARK: Reads

    /// Window-level changes are cheaper to catch with a full read than to trace to a node.
    static let fullReadNotifications: Set<String> = ["AXWindowMoved", "AXWindowResized", "AXUIElementDestroyed", "AXMenuOpened", "AXMenuClosed"]

    func appChanged(_ pid: pid_t, _ element: ElementRef, _ name: String) {
        for (id, c) in captures where c.info.pid == pid {
            if Self.fullReadNotifications.contains(name) || c.dirty.count >= 8 { c.needFull = true } else { c.dirty.insert(element) }
            read(id, full: false)
        }
    }

    func backgroundCheck() {
        for (id, c) in captures where Date().timeIntervalSince(c.lastRead) >= options.backgroundCheck * 0.9 { read(id) }
    }

    enum ReadResult {
        case full(CNode, ReadStats)
        case subtrees([UInt32: CNode], ReadStats)
        case nothing          // every notification was about another window
        case noWindow
    }

    /// Reads the window on its app's queue, unless a read is running (then one more follows it). With
    /// `full: false` (notifications) only the nodes of the elements in `dirty` are re-read, if possible.
    func read(_ windowID: UInt32, full: Bool = true) {
        guard let c = captures[windowID] else { return }
        if full { c.needFull = true }
        guard !c.reading else { c.readAgain = true; return }
        c.reading = true
        let info = c.info
        var element = c.element
        var opts = ReadOptions()
        if c.tracker.tree != nil { opts.styles = c.styles }   // structure first (D19)
        let queues = appQueues
        opts.shouldYield = { queues.actionWaiting(info.pid) }
        let index: TreeIndex? = !c.needFull && !c.dirty.isEmpty ? c.tracker.tree.map(TreeIndex.init) : nil
        let dirty = c.dirty
        c.dirty.removeAll()
        c.needFull = false
        queues.queue(info.pid).async { [weak self] in
            if element == nil {
                let b = info.bounds
                element = WindowServer.axWindow(pid: info.pid, windowID: info.windowID,
                                                bounds: CGRect(x: Int(b.x), y: Int(b.y), width: Int(b.w), height: Int(b.h)))
            }
            var result = ReadResult.noWindow
            if let element {
                result = index.flatMap { Self.readSubtrees(dirty, index: $0, pid: info.pid, options: opts) }
                    ?? { let (t, s) = AXReader.read(element, options: opts); return .full(t, s) }()
            } else {
                self?.log("window \(windowID): no AX window (on another Space, or the app isn't answering)")
            }
            self?.queue.async { self?.finished(windowID, element: element, result: result) }
        }
    }

    /// On the app's queue: the nodes behind the notified elements, re-read. Nil means read it all.
    static func readSubtrees(_ dirty: Set<ElementRef>, index: TreeIndex, pid: pid_t, options: ReadOptions) -> ReadResult? {
        var targets = Set<UInt32>()
        for ref in dirty {
            switch Subtrees.owner(of: ref, in: index, pid: pid) {
            case .node(let id): targets.insert(id)
            case .elsewhere: break
            case .unknown: return nil
            }
        }
        if targets.isEmpty { return .nothing }
        targets = index.outermost(targets)
        guard !targets.contains(index.rootID), targets.count <= 4 else { return nil }
        var parts: [UInt32: CNode] = [:]
        var total = ReadStats()
        for id in targets {
            guard let ref = index.refOf[id] else { return nil }
            var o = options
            o.clip = index.clipOf[id]
            o.subtree = true
            let (t, s) = AXReader.read(ref.element, options: o)
            parts[id] = t
            total.elements += s.elements; total.calls += s.calls; total.errors += s.errors; total.timeouts += s.timeouts
            total.ms += s.ms; total.styleReads += s.styleReads; total.styleMs += s.styleMs
            total.aborted = total.aborted || s.aborted
            if s.aborted { break }
        }
        return .subtrees(parts, total)
    }

    /// Delivers acks that no patch has carried yet in an empty patch.
    private func flushAcks(_ windowID: UInt32, seq: UInt32) {
        guard let c = captures[windowID], c.pendingAcks.contains(seq), c.tracker.tree != nil else { return }
        var p = c.tracker.emptyPatch()
        p.ackedSeqs = c.pendingAcks
        c.pendingAcks.removeAll()
        c.publish(p)
    }

    private func finished(_ windowID: UInt32, element: AXUIElement?, result: ReadResult) {
        guard let c = captures[windowID] else { return }
        c.reading = false
        c.element = element
        var got: (CNode, ReadStats, subtree: Bool)?
        switch result {
        case .full(let t, let s): got = (t, s, false); c.lastRead = Date()
        case .subtrees(let parts, let s):
            if let cur = c.tracker.tree, let t = Subtrees.splice(cur, parts) { got = (t, s, true) }
            else { c.needFull = true; c.readAgain = true }   // a target went away meanwhile
        case .nothing, .noWindow: c.lastRead = Date()
        }
        if let g = got, g.1.aborted {
            // An action was waiting (D74): this read is partial. Read again after it.
            c.needFull = true; c.readAgain = true
            if options.verbose { log(String(format: "window %d: %@ read stopped for an action after %d elements", windowID, g.subtree ? "subtree" : "full", g.1.elements)) }
        } else if let (tree, stats, subtree) = got {
            c.lastMs = stats.ms
            // A read that hit timeouts is partial; publishing it would make nodes vanish and come back.
            // Keep the last good tree (if any) and try again (up to 3 times, then take what we got).
            // The first read too: a partial snapshot would show a window with pieces missing.
            if stats.timeouts > 0 && c.droppedReads < 3 {
                c.droppedReads += 1
                if options.verbose { log("window \(windowID): dropped a read with \(stats.timeouts) timeouts") }
                queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.read(windowID) }
                if c.readAgain { c.readAgain = false }
                return
            }
            c.droppedReads = 0
            if !subtree && stats.elements <= 1 && stats.errors > 0 { c.element = nil }   // window gone or recreated: look it up again
            let change = c.tracker.update(tree)
            if case .unchanged = change {} else { layoutChanged(c) }
            switch change {
            case .unchanged:
                break
            case .snapshot:
                c.pendingAcks.removeAll()   // a snapshot contains the effects
                c.recent.clear()        // and older patches can't be replayed onto it
                if let snap = c.tracker.snapshot() { c.subscribers.forEach { $0.send(snapshot: snap) } }
                if options.verbose { log(String(format: "window %d: snapshot, %d nodes, %.0f ms", windowID, tree.count, stats.ms)) }
                updateTitle(windowID, tree)
                if stats.styleReads == 0 { c.readAgain = true }   // styles follow right away
            case .patch(var p):
                p.ackedSeqs = c.pendingAcks
                c.pendingAcks.removeAll()
                c.publish(p)
                if options.verbose {
                    let styles = stats.styleReads > 0 ? String(format: " (%d style reads, %.0f ms)", stats.styleReads, stats.styleMs) : ""
                    let kind = subtree ? String(format: " (subtree read, %d elements)", stats.elements) : ""
                    log(String(format: "window %d: rev %d, %d ops, %.0f ms%@%@", windowID, p.rev, p.ops.count, stats.ms, kind, styles))
                }
            }
        }
        // needFull says whether it must be a full read; otherwise only the notified nodes.
        if c.readAgain { c.readAgain = false; read(windowID, full: false) }
    }

    // MARK: Pixels (D16, D25)

    private func startPixels(_ c: Capture) {
        guard pixelsAllowed else { return }
        if let stream = c.stream { if let t = c.tracker.tree { stream.update(frame: t.frame, scale: c.scale) }; return }
        let id = c.info.windowID
        let stream = WindowStream(windowID: id, scale: c.scale, queue: c.pixelQueue, onFrame: { [weak self, weak c] image in
            guard let c else { return }
            c.pixels.frame = image
            self?.sample(c)
        }, onStop: { [weak self] reason in
            self?.queue.async {
                guard let self, let c = self.captures[id], c.stream != nil else { return }
                c.stream = nil
                if self.options.verbose { self.log("window \(id): pixel stream stopped: \(reason)") }
            }
        })
        c.stream = stream
        stream.start()
    }

    /// New layout: new regions for the sampler, which runs again on the last frame (the frame for a
    /// layout change often arrives before the AX read that sees it).
    private func layoutChanged(_ c: Capture) {
        guard let tree = c.tracker.tree, c.stream != nil else { return }
        c.pixels.regions = PixelSampler.regions(tree)
        c.stream?.update(frame: tree.frame, scale: c.scale)
        c.pixelQueue.async { [weak self, weak c] in if let c { self?.sample(c) } }
    }

    /// On the pixel queue: sample the last frame, then publish what changed on the host queue.
    private func sample(_ c: Capture) {
        guard let image = c.pixels.frame else { return }
        let regions = c.pixels.regions
        guard !regions.isEmpty else { return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let fields = PixelSampler.sample(image, regions, store: blobs)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        queue.async { [weak self, weak c] in
            guard let self, let c, self.captures[c.info.windowID] === c, let p = c.tracker.setPixels(fields) else { return }
            c.publish(p)
            if self.options.verbose {
                let icons = fields.values.filter { !$0.icon.isEmpty }.count, fills = fields.values.filter { $0.fill != 0 }.count
                self.log(String(format: "window %d: rev %d, pixels: %d updates (%d fills, %d patches; %d blobs, %d KB), %.1f ms",
                                c.info.windowID, p.rev, p.ops.count, fills, icons, self.blobs.count, self.blobs.totalBytes / 1024, ms))
            }
        }
    }

    /// Without Screen Recording the window server gives no titles; use the AX title (D20).
    private func updateTitle(_ windowID: UInt32, _ tree: CNode) {
        guard var w = windows[windowID], w.title.isEmpty, let title = tree.label, !title.isEmpty else { return }
        w.title = title
        windows[windowID] = w
        var d = MLWindowDelta(); d.addedOrChanged = [w]
        server.broadcast(control: .with { $0.windowDelta = d })
    }
}
