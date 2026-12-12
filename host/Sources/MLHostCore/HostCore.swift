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
    /// Only these apps' windows are listed (names or bundle IDs, lowercase); nil = all. The menu bar
    /// app's app picker changes it at run time (`setApps`).
    public var apps: Set<String>?
    /// Never streamed (D27): listed as excluded placeholders.
    public var excluded: Set<String> = ["com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7"]
    public var backgroundCheck: TimeInterval = 1.0
    /// Fills and pixel patches from a low-res capture of each full-detail window (D16, D25). Needs
    /// Screen Recording; without it windows still stream, with default colours and no icons.
    public var pixels = true
    public var verbose = false
    /// Resize full-detail windows to the client's panel budget (D38, D76).
    public var resize = true
    /// Apps that keep their size (D128): they don't reflow well. Names or bundle IDs, lowercase.
    public var keepSize: Set<String> = ["com.tinyspeck.slackmacgap"]
    public init() {}
}

public final class HostCore: ServerDelegate {
    public let queue = DispatchQueue(label: "dev.macland.host", qos: .userInitiated)
    public let server: Server
    var options: HostOptions
    /// Apps with on-screen windows, listed or not: what the app picker offers.
    var onScreenApps: [AppEntry] = []
    let appQueues = AppQueues()
    var observers: AppObservers!
    var windows: [UInt32: MLWindowInfo] = [:]
    var order: [UInt32] = []
    var captures: [UInt32: Capture] = [:]
    var timers: [DispatchSourceTimer] = []
    public let blobs = BlobStore()
    let rateLimiter = RateLimiter()
    /// D27: everything stops until the user resumes (the menu bar's one-click pause).
    public private(set) var paused = false
    /// D21: apps whose reads keep timing out.
    var health: [pid_t: AppHealth] = [:]

    /// An app goes stale after `limit` timed-out reads in a row: AX reads of its windows pause, backing
    /// off from 5 s to 60 s, while their video carries on (D138), and viewers hear APP_NOT_RESPONDING.
    /// The first clean read clears it.
    final class AppHealth {
        static let limit = 3
        var badReads = 0
        var stale = false
        var until = Date.distantPast
        var backoff: TimeInterval = 5
    }
    /// Original frames of resized windows, on disk (D76).
    public let frames = WindowFrames(file: SupportFiles.directory.appendingPathComponent("frames.json"))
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
        /// Video (D138), used on the pixel queue: one encoder per codec viewers asked for, and the last
        /// frame, so a new viewer or a keyframe request gets a picture even when nothing changes.
        var encoders: [MLVideoCodec: VideoEncoder] = [:]
        var lastBuffer: (buffer: CVPixelBuffer, points: CGSize)?
        var cornerRadius: CGFloat = 0
        /// On the host queue: frames and bytes since the last log line.
        var videoStats = (frames: 0, bytes: 0, keys: 0, since: Date())
        var idle: Bool { subscribers.isEmpty && parked.isEmpty }
        /// Resize budget (D38, D76): each subscriber's detail and its window-specific budget, the size
        /// we want (nil = the window's own), and the one the app queue last applied.
        var detail: [ObjectIdentifier: MLDetail] = [:]
        var windowBudget: [ObjectIdentifier: MLPanelBudget] = [:]
        var wantSize: CGSize?
        var doneSize: CGSize?
        var resizeBusy = false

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
        var options = options
        options.apps = options.apps.map { Set($0.map { $0.lowercased() }) }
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
        queue.sync { restoreLeftovers(); refreshWindows() }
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
        guard let apps = options.apps else { return true }
        return apps.contains(w.appName.lowercased()) || apps.contains(w.bundleID.lowercased())
    }

    public struct AppEntry: Sendable, Hashable {
        public var name: String
        public var bundleID: String
        public init(name: String, bundleID: String) { self.name = name; self.bundleID = bundleID }
    }

    /// Which apps are streamed (names or bundle IDs; nil = all). Windows of apps taken off the list leave
    /// the viewers' window lists, and resized ones get their size back.
    public func setApps(_ apps: Set<String>?) {
        queue.async { [self] in
            let new = apps.map { Set($0.map { $0.lowercased() }) }
            guard new != options.apps else { return }
            options.apps = new
            log(new.map { "streaming \($0.count) app\($0.count == 1 ? "" : "s")" } ?? "streaming all apps")
            refreshWindows()
        }
    }

    func refreshWindows() {
        var fresh: [UInt32: MLWindowInfo] = [:]
        var freshOrder: [UInt32] = []
        let all = WindowServer.windows()
        var seen = Set<String>()
        onScreenApps = all.compactMap { w in
            let key = w.bundleID.isEmpty ? w.appName : w.bundleID
            return seen.insert(key).inserted ? AppEntry(name: w.appName, bundleID: w.bundleID) : nil
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let stillOpen = Set(all.map(\.windowID))
        for var w in all where allowed(w) {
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
        for id in removed {
            if stillOpen.contains(id) { drop(id) }   // taken off the list: put its size back
            else { captures.removeValue(forKey: id); frames.remove(id) }   // closed: nothing to restore
        }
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
            guard let c = captures[windowID] else { return }
            c.subscribers.removeAll { $0 === s }
            forget(s, in: c)
            if c.idle { drop(windowID) } else { updateVideo(c); applyBudget(c) }
            return
        }
        guard let info = windows[windowID], !info.excluded else { return }
        if options.verbose { log("window \(windowID): subscribed (\(sub.detail))") }
        let c = captures[windowID] ?? Capture(info: info)
        captures[windowID] = c
        if !c.subscribers.contains(where: { $0 === s }) { c.subscribers.append(s) }
        c.pixelsPerPoint[ObjectIdentifier(s)] = sub.pixelsPerPoint
        note(sub, of: s, in: c)
        observers.watch(info.pid)
        if let snap = c.tracker.snapshot() { s.send(snapshot: snap) } else { read(windowID) }
        tellIfStale(s, c)
        startPixels(c)
        updateVideo(c)
        applyBudget(c)
        if sub.video { session(s, keyframe: windowID) }
    }

    /// Re-encodes the window's last frame as a keyframe for this session's codec.
    public func session(_ s: Session, keyframe windowID: UInt32) {
        guard let c = captures[windowID], let codec = s.videoCodec else { return }
        c.pixelQueue.async { [weak c] in
            guard let c, let enc = c.encoders[codec] else { return }
            enc.requestKeyframe()
            if let last = c.lastBuffer { enc.encode(last.buffer, points: last.points, cornerRadius: c.cornerRadius, captureUs: UInt64(Date().timeIntervalSince1970 * 1e6)) }
        }
    }

    public func session(_ s: Session, resync windowID: UInt32) {
        if let snap = captures[windowID]?.tracker.snapshot() { s.send(snapshot: snap) }
    }

    /// A dropped session that can be resumed keeps its windows captured (D33), so revisions carry on.
    public func sessionClosed(_ s: Session) {
        let until = Date().addingTimeInterval(ResumeStore.lifetime)
        for (id, c) in captures where c.subscribers.contains(where: { $0 === s }) {
            c.subscribers.removeAll { $0 === s }
            forget(s, in: c)
            // A parked session keeps the window's size until it expires (D33), so a resume doesn't reflow it twice.
            if let token = s.parkedAs { c.parked[token] = until }
            if c.idle { drop(id) } else { updateVideo(c); if c.parked.isEmpty { applyBudget(c) } }
        }
    }

    public func session(_ s: Session, resume sub: MLSubscribe, clientRev: UInt32?, token: Data) {
        let windowID = sub.windowID
        guard let c = captures[windowID] else {   // no longer captured: a snapshot
            if options.verbose { log("window \(windowID): resumed, but no longer captured") }
            session(s, subscribe: sub); return
        }
        c.parked[token] = nil
        tellIfStale(s, c)
        guard windows[windowID]?.excluded == false else { if c.idle { drop(windowID) }; return }
        if !c.subscribers.contains(where: { $0 === s }) { c.subscribers.append(s) }
        c.pixelsPerPoint[ObjectIdentifier(s)] = sub.pixelsPerPoint
        note(sub, of: s, in: c)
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
        updateVideo(c)
        applyBudget(c)
        if sub.video { session(s, keyframe: windowID) }
    }

    /// Forgets dropped sessions after ResumeStore.lifetime, and the windows only they kept captured.
    func expireParked(now: Date = Date()) {
        server.resume.expire(now: now)
        for (id, c) in captures where !c.parked.isEmpty {
            c.parked = c.parked.filter { $0.value > now }
            if c.idle { drop(id) } else if c.parked.isEmpty { applyBudget(c) }
        }
    }

    public func session(_ s: Session, action a: MLAction) {
        if windows[a.windowID]?.excluded == true { s.ack(seq: a.seq, status: .excluded, reason: "excluded app"); return }   // D27
        if paused { s.ack(seq: a.seq, status: .busy, reason: "streaming is paused on the Mac"); return }
        guard let c = captures[a.windowID], let pid = Optional(c.info.pid) else {
            s.ack(seq: a.seq, status: .targetGone, reason: "window not captured"); return
        }
        // D77: a glitch on the phone can't run away with an app.
        guard rateLimiter.allow(pid) else { s.ack(seq: a.seq, status: .rateLimited, reason: "over 20 actions/s"); return }
        guard let node = c.tracker[a.node] ?? (a.node == 0 ? c.tracker.tree : nil) else {
            s.ack(seq: a.seq, status: .targetGone, reason: "no node \(a.node)"); return   // never guess (D70)
        }
        let target = Router.Target(window: c.element, windowID: c.info.windowID, pid: pid)
        let app = c.info.appName
        let queues = appQueues
        queues.actionQueued(pid)
        queues.queue(pid).async { [weak self] in
            queues.actionStarted(pid)
            let t0 = DispatchTime.now().uptimeNanoseconds
            let r = Router.perform(a, on: node, in: target)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            self?.queue.async {
                guard let self else { return }
                s.ack(seq: a.seq, status: r.status, reason: r.reason)
                // Every fallback is logged (D72): the log shows which apps need adapters. No labels: they can be personal.
                if let f = r.fallback { self.log("fallback: \(app) \(a.type) → \(f) (\(r.status))") }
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

    public func sessionBudgetChanged(_ s: Session) {
        for c in captures.values where c.subscribers.contains(where: { $0 === s }) { applyBudget(c) }
    }

    // MARK: Pause and status (D27, the menu bar app)

    /// Stops capture, reads and actions (and their pixel streams) until resumed; clients are told.
    public func setPaused(_ p: Bool) {
        queue.async { [self] in
            guard p != paused else { return }
            paused = p
            var st = MLHostState(); st.condition = p ? .streamingPaused : .ok
            server.broadcast(control: .with { $0.hostState = st })
            log(p ? "streaming paused" : "streaming resumed")
            for (id, c) in captures {
                if p {
                    c.stream?.stop(); c.stream = nil
                } else {
                    startPixels(c); updateVideo(c); read(id)
                    for s in c.subscribers where s.videoCodec != nil { session(s, keyframe: id) }
                }
            }
        }
    }

    public struct Status: Sendable {
        public var paused: Bool
        /// Connected clients' device IDs, and paired devices (id, name, last seen).
        public var connected: [String]
        public var devices: [PairedDevice]
        /// Windows being captured for someone, and the apps they belong to.
        public var windows: Int
        public var apps: [String]
        public var pixelsAllowed: Bool
        public var excluded: [String]
        /// Apps with on-screen windows, and the ones chosen for streaming (nil = all).
        public var running: [AppEntry]
        public var chosen: Set<String>?
        public var streaming: Bool { !paused && windows > 0 }
    }

    public func status() -> Status {
        queue.sync {
            Status(paused: paused,
                   connected: server.sessions.compactMap { $0.hello?.deviceID },
                   devices: server.auth.devices.values.sorted { $0.pairedAt < $1.pairedAt },
                   windows: captures.values.filter { !$0.subscribers.isEmpty }.count,
                   apps: Array(Set(captures.values.filter { !$0.subscribers.isEmpty }.map(\.info.appName))).sorted(),
                   pixelsAllowed: pixelsAllowed,
                   excluded: options.excluded.sorted(),
                   running: onScreenApps,
                   chosen: options.apps)
        }
    }

    /// Forgets a paired device and drops its connections (D79).
    public func revoke(_ deviceID: String) {
        queue.async { [self] in
            server.auth.revoke(deviceID)
            server.sessions.filter { $0.hello?.deviceID == deviceID }.forEach { $0.close("device removed on the Mac") }
        }
    }

    // MARK: Stale apps (D21)

    func noteRead(_ c: Capture, timedOut: Bool) {
        let pid = c.info.pid
        let h = health[pid] ?? AppHealth()
        health[pid] = h
        if !timedOut {
            if h.stale { log("\(c.info.appName) is responding again"); tell(c.info, .ok) }
            health[pid] = nil
            return
        }
        h.badReads += 1
        guard h.badReads >= AppHealth.limit else { return }
        if !h.stale { log("\(c.info.appName) isn't responding: pausing its reads (video carries on)"); tell(c.info, .appNotResponding) }
        h.stale = true
        h.until = Date().addingTimeInterval(h.backoff)
        h.backoff = min(60, h.backoff * 2)
    }

    /// A new or resumed viewer of a stale app's window hears about it.
    func tellIfStale(_ s: Session, _ c: Capture) {
        if paused { var st = MLHostState(); st.condition = .streamingPaused; s.send(control: .with { $0.hostState = st }) }
        guard health[c.info.pid]?.stale == true else { return }
        var st = MLHostState(); st.condition = .appNotResponding; st.windowID = c.info.windowID; st.bundleID = c.info.bundleID
        s.send(control: .with { $0.hostState = st })
    }

    /// Tells the viewers of the app's windows about it.
    func tell(_ info: MLWindowInfo, _ condition: MLHostCondition) {
        for c in captures.values where c.info.pid == info.pid {
            var st = MLHostState(); st.condition = condition; st.windowID = c.info.windowID; st.bundleID = info.bundleID
            c.subscribers.forEach { $0.send(control: .with { $0.hostState = st }) }
        }
    }

    // MARK: Resize budget (D38, D76, D127, D128)

    func note(_ sub: MLSubscribe, of s: Session, in c: Capture) {
        let k = ObjectIdentifier(s)
        c.detail[k] = sub.detail
        c.windowBudget[k] = sub.hasBudget && sub.budget.widthPt > 0 ? sub.budget : nil
    }

    func forget(_ s: Session, in c: Capture) {
        let k = ObjectIdentifier(s)
        c.pixelsPerPoint[k] = nil; c.detail[k] = nil; c.windowBudget[k] = nil
    }

    /// The size full-detail viewers want: the widest budget among them (nobody gets less than they asked
    /// for); nil = leave the window as it is.
    func wantedSize(_ c: Capture) -> CGSize? {
        guard options.resize, !options.keepSize.contains(c.info.bundleID.lowercased()), !options.keepSize.contains(c.info.appName.lowercased()) else { return nil }
        var w: UInt32 = 0, h: UInt32 = 0
        for s in c.subscribers where c.detail[ObjectIdentifier(s)] == .full {
            guard let b = c.windowBudget[ObjectIdentifier(s)] ?? s.budget else { continue }
            w = max(w, b.widthPt); h = max(h, b.heightPt)
        }
        return w > 0 ? CGSize(width: Int(w), height: Int(h)) : nil
    }

    /// Resizes the window to what its viewers want, or puts it back, on the app's queue.
    func applyBudget(_ c: Capture) {
        c.wantSize = wantedSize(c)
        guard c.wantSize != c.doneSize, !c.resizeBusy, let element = c.element else { return }
        let want = c.wantSize
        let id = c.info.windowID, pid = c.info.pid, bundle = c.info.bundleID, app = c.info.appName
        let frames = self.frames
        c.resizeBusy = true
        appQueues.queue(pid).async { [weak self] in
            var note = ""
            if let want {
                if frames[id] == nil {
                    if let f = Resizer.frame(element), Resizer.resizable(element) {
                        frames.saveOriginal(id, .init(pid: pid, bundleID: bundle, original: f))
                    } else { note = "can't be resized" }
                }
                if let saved = frames[id] {
                    let target = Resizer.target(budget: want, current: saved.original.size)
                    if let got = Resizer.resize(element, to: target) {
                        frames.setApplied(id, got.size)
                        note = String(format: "resized to %.0f×%.0f pt (asked %.0f×%.0f)", got.width, got.height, target.width, target.height)
                    }
                }
            } else if let saved = frames.remove(id) {
                note = Resizer.restore(element, saved) ? "size restored" : "resized on the Mac meanwhile: left as it is"
            }
            self?.queue.async {
                guard let self else { return }
                if !note.isEmpty { self.log("window \(id) (\(app)): \(note)") }
                guard let c = self.captures[id] else { return }
                c.resizeBusy = false
                c.doneSize = want
                if c.wantSize != c.doneSize { self.applyBudget(c) }
                // The app reflows: read once it settles (S5: 0.25–0.9 s native, longer for web views).
                for d in [0.3, 1.0] { self.queue.asyncAfter(deadline: .now() + d) { [weak self] in self?.read(id) } }
            }
        }
    }

    /// Stops capturing a window and gives it back its own size.
    func drop(_ id: UInt32) {
        guard let c = captures.removeValue(forKey: id) else { return }
        guard let saved = frames.remove(id) else { return }
        let element = c.element ?? WindowServer.axWindow(pid: c.info.pid, windowID: id, bounds: bounds(c.info))
        guard let element else { return }
        let app = c.info.appName
        appQueues.queue(c.info.pid).async { [weak self] in
            let ok = Resizer.restore(element, saved)
            self?.queue.async { self?.log("window \(id) (\(app)): \(ok ? "size restored" : "resized on the Mac meanwhile: left as it is")") }
        }
    }

    func bounds(_ info: MLWindowInfo) -> CGRect {
        CGRect(x: Int(info.bounds.x), y: Int(info.bounds.y), width: Int(info.bounds.w), height: Int(info.bounds.h))
    }

    /// Frames left on disk by a host that didn't get to restore them (a crash): put back the ones whose
    /// window is still open in the same app.
    func restoreLeftovers() {
        let left = frames.all
        guard !left.isEmpty else { return }
        let open = Dictionary(WindowServer.windows().map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, saved) in left {
            frames.remove(id)
            guard let info = open[id], info.pid == saved.pid,
                  let element = WindowServer.axWindow(pid: info.pid, windowID: id, bounds: bounds(info)) else { continue }
            appQueues.queue(info.pid).async { [weak self] in
                let ok = Resizer.restore(element, saved)
                self?.queue.async { self?.log("window \(id) (\(info.appName)): \(ok ? "size restored after a crash" : "left as it is")") }
            }
        }
    }

    /// Before quitting: every resized window gets its size back (waits up to `timeout`).
    public func shutdown(timeout: TimeInterval = 3) {
        let group = DispatchGroup()
        let work: [(pid_t, AXUIElement, WindowFrames.Entry, UInt32)] = queue.sync {
            captures.values.compactMap { c in
                guard let saved = frames[c.info.windowID], let e = c.element else { return nil }
                return (c.info.pid, e, saved, c.info.windowID)
            }
        }
        for (pid, element, saved, id) in work {
            group.enter()
            appQueues.queue(pid).async { [frames] in
                _ = Resizer.restore(element, saved)
                frames.remove(id)
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + timeout)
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
        if paused { return }
        if let h = health[c.info.pid], h.stale, Date() < h.until { return }   // D21: let it recover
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
        if element != nil, c.wantSize != c.doneSize { applyBudget(c) }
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
            // Unhealthy: calls timed out, or the read failed at the window itself (a stopped app can answer
            // with errors other than timeouts).
            noteRead(c, timedOut: stats.timeouts > 0 || (stats.errors > 0 && stats.elements <= 1))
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
        guard pixelsAllowed, !paused else { return }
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

    /// Who watches the window's pixels (D138) decides the codecs and the frame rate (30 by default, at most
    /// 60; 2 when nobody watches and only the sampler needs frames).
    private func updateVideo(_ c: Capture) {
        let id = c.info.windowID
        let viewers = c.subscribers.filter { $0.subscriptions[id]?.video == true && $0.videoCodec != nil }
        let codecs = Set(viewers.compactMap(\.videoCodec))
        let fps = viewers.map { s -> Int in let f = Int(s.subscriptions[id]?.maxFps ?? 0); return f == 0 ? 30 : min(f, 60) }.max() ?? 2
        guard let stream = c.stream else { return }
        stream.update(frame: c.tracker.tree?.frame ?? .zero, scale: c.scale, fps: fps)
        stream.nativeColor = codecs.contains(.pngTiles)
        c.pixelQueue.async { [weak self, weak c] in
            guard let self, let c else { return }
            for codec in c.encoders.keys where !codecs.contains(codec) { c.encoders[codec]?.invalidate(); c.encoders[codec] = nil }
            for codec in codecs where c.encoders[codec] == nil {
                c.encoders[codec] = VideoEncoder(codec: codec) { [weak self, weak c] f in
                    self?.queue.async { if let self, let c { self.deliver(f, c) } }
                }
            }
            if codecs.isEmpty { stream.onBuffer = nil; c.lastBuffer = nil; return }
            stream.onBuffer = { [weak c] buffer, points, us, dirty in
                guard let c else { return }
                c.lastBuffer = (buffer, points)
                let corner = VideoEncoder.cornerRadius(buffer, pixelsPerPoint: points.width > 0 ? CGFloat(CVPixelBufferGetWidth(buffer)) / points.width : 1)
                c.cornerRadius = corner
                for enc in c.encoders.values { enc.encode(buffer, points: points, cornerRadius: corner, captureUs: us, dirty: dirty) }
            }
        }
    }

    /// On the host queue: an encoded frame to each viewer that uses its codec.
    private func deliver(_ e: EncodedFrame, _ c: Capture) {
        guard captures[c.info.windowID] === c else { return }
        var f = MLVideoFrame()
        f.windowID = c.info.windowID; f.codec = e.codec; f.keyframe = e.keyframe
        f.width = UInt32(e.width); f.height = UInt32(e.height)
        f.pointsW = Float(e.points.width); f.pointsH = Float(e.points.height)
        f.captureUs = e.captureUs; f.data = e.data; f.cornerRadius = Float(e.cornerRadius)
        f.tiles = e.tiles.map { t in var m = MLTile(); m.x = UInt32(t.x); m.y = UInt32(t.y); m.png = t.png; return m }
        for s in c.subscribers where s.videoCodec == e.codec { s.send(video: f) }
        guard options.verbose else { return }
        c.videoStats.frames += 1; c.videoStats.bytes += e.data.count + e.tiles.reduce(0) { $0 + $1.png.count }; c.videoStats.keys += e.keyframe ? 1 : 0
        let dt = Date().timeIntervalSince(c.videoStats.since)
        if dt >= 5 {
            log(String(format: "window %d: video %@ %dx%d, %.1f fps, %.0f KB/s, %d keyframes", c.info.windowID, "\(e.codec)", e.width, e.height,
                       Double(c.videoStats.frames) / dt, Double(c.videoStats.bytes) / dt / 1024, c.videoStats.keys))
            c.videoStats = (0, 0, 0, Date())
        }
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
