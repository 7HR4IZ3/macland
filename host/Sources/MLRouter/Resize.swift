// Window resize budget (D38, D76, D127, D128; docs/action-router.md §7). A full-detail window is resized
// to the panel budget so the app reflows; its original frame is saved to disk first and put back when the
// window leaves full detail, when the host quits, or at the next launch after a crash. A window the user
// has resized on the Mac since is left alone.

import ApplicationServices
import Foundation

public enum Resizer {
    /// S5: Xcode timed out at 1 s and resized anyway.
    public static let timeout: Float = 2.0

    public static func frame(_ w: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, "AXPosition" as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(w, "AXSize" as CFString, &s) == .success, let p, let s else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    public static func resizable(_ w: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(w, "AXSize" as CFString, &settable) == .success && settable.boolValue
    }

    @discardableResult
    static func set(_ w: AXUIElement, size: CGSize) -> AXError {
        var v = size
        return AXUIElementSetAttributeValue(w, "AXSize" as CFString, AXValueCreate(.cgSize, &v)!)
    }

    @discardableResult
    static func set(_ w: AXUIElement, origin: CGPoint) -> AXError {
        var v = origin
        return AXUIElementSetAttributeValue(w, "AXPosition" as CFString, AXValueCreate(.cgPoint, &v)!)
    }

    /// The size to ask for: the budget's sides, the window's own where the budget has none (0).
    public static func target(budget: CGSize, current: CGSize) -> CGSize {
        CGSize(width: budget.width > 0 ? budget.width : current.width, height: budget.height > 0 ? budget.height : current.height)
    }

    /// Asks for `size` and returns the frame the window reports afterwards (D127: the app's minimum wins).
    public static func resize(_ w: AXUIElement, to size: CGSize) -> CGRect? {
        AXUIElementSetMessagingTimeout(w, timeout)
        set(w, size: size)
        return frame(w)
    }

    /// Puts the original frame back, unless the window was resized on the Mac since we set it.
    public static func restore(_ w: AXUIElement, _ saved: WindowFrames.Entry) -> Bool {
        AXUIElementSetMessagingTimeout(w, timeout)
        guard let now = frame(w) else { return false }
        if let applied = saved.applied, abs(now.width - applied.width) > 2 || abs(now.height - applied.height) > 2 { return false }
        set(w, size: saved.original.size)
        set(w, origin: saved.original.origin)
        return true
    }
}

/// Original frames of the windows the host resized, in `frames.json` (0600) so a crash doesn't leave
/// Mac windows at the headset's size. Window IDs stay the same while the app runs; an entry whose
/// window or app is gone is dropped. No titles: they can be personal.
public final class WindowFrames: @unchecked Sendable {
    public struct Entry: Codable, Equatable {
        public var pid: Int32
        public var bundleID: String
        public var original: CGRect
        /// What the window reported after our resize.
        public var applied: CGSize?
        public init(pid: Int32, bundleID: String, original: CGRect, applied: CGSize? = nil) {
            self.pid = pid; self.bundleID = bundleID; self.original = original; self.applied = applied
        }
    }

    public let file: URL
    private var entries: [UInt32: Entry] = [:]
    private let lock = NSLock()

    public init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let e = try? JSONDecoder().decode([String: Entry].self, from: data) {
            for (k, v) in e { if let id = UInt32(k) { entries[id] = v } }
        }
    }

    public var all: [UInt32: Entry] { lock.lock(); defer { lock.unlock() }; return entries }
    public subscript(id: UInt32) -> Entry? { lock.lock(); defer { lock.unlock() }; return entries[id] }

    /// Keeps the first original: resizing again doesn't overwrite it.
    public func saveOriginal(_ id: UInt32, _ e: Entry) {
        lock.lock(); if entries[id] == nil { entries[id] = e }; lock.unlock()
        write()
    }

    public func setApplied(_ id: UInt32, _ size: CGSize) {
        lock.lock(); entries[id]?.applied = size; lock.unlock()
        write()
    }

    @discardableResult
    public func remove(_ id: UInt32) -> Entry? {
        lock.lock(); let e = entries.removeValue(forKey: id); lock.unlock()
        write()
        return e
    }

    private func write() {
        lock.lock()
        let e = Dictionary(uniqueKeysWithValues: entries.map { (String($0.key), $0.value) })
        lock.unlock()
        if e.isEmpty { try? FileManager.default.removeItem(at: file); return }
        guard let data = try? JSONEncoder().encode(e) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
