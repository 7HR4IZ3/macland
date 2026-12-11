// Window list from the window server for every window (D20), the AX element for a CGWindowID (D94),
// and one serial queue per app for AX calls (D21, D101).

import AppKit
import ApplicationServices
import Foundation
import MLProtocol

public enum WindowServer {
    /// On-screen app windows, front to back. Titles need Screen Recording; without it they're filled
    /// in from the AX title when a window is read.
    public static func windows(excludingPID own: pid_t = getpid()) -> [MLWindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var apps: [pid_t: NSRunningApplication?] = [:]
        var out: [MLWindowInfo] = []
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let id = w[kCGWindowNumber as String] as? UInt32,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            let bounds = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard bounds.width >= 40, bounds.height >= 40 else { continue }
            let app = apps[pid] ?? NSRunningApplication(processIdentifier: pid)
            apps[pid] = app
            guard let app, app.activationPolicy == .regular else { continue }
            var info = MLWindowInfo()
            info.windowID = id
            info.pid = pid
            info.bundleID = app.bundleIdentifier ?? ""
            info.appName = app.localizedName ?? (w[kCGWindowOwnerName as String] as? String ?? "")
            info.title = w[kCGWindowName as String] as? String ?? ""
            var r = MLRect()
            r.x = Int32(bounds.minX); r.y = Int32(bounds.minY); r.w = UInt32(bounds.width); r.h = UInt32(bounds.height)
            info.bounds = r
            out.append(info)
        }
        return out
    }

    /// `_AXUIElementGetWindow` (private, but stable for a decade and used by every window manager)
    /// maps an AX window to its CGWindowID. Looked up at runtime so a missing symbol isn't fatal.
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindow: GetWindow? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(sym, to: GetWindow.self)
    }()

    public static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let getWindow, getWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    /// The AX window element for a CGWindowID. Call on the app's queue.
    public static func axWindow(pid: pid_t, windowID: CGWindowID, bounds: CGRect? = nil) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, Attr.windows as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        if let match = windows.first(where: { Self.windowID(of: $0) == windowID }) { return match }
        // Fallback without the private call: the window with the same frame.
        guard let bounds else { return nil }
        return windows.first { w in
            var p: CFTypeRef?, s: CFTypeRef?
            AXUIElementCopyAttributeValue(w, Attr.position as CFString, &p)
            AXUIElementCopyAttributeValue(w, Attr.size as CFString, &s)
            guard let o = AX.point(p), let z = AX.size(s) else { return false }
            return abs(o.x - bounds.minX) < 2 && abs(o.y - bounds.minY) < 2 && abs(z.width - bounds.width) < 2 && abs(z.height - bounds.height) < 2
        }
    }
}

/// One plain serial queue per app for every AX call to it, never Swift's cooperative pool (D21, D101).
/// Actions and reads share it, so they run in order (D74).
public final class AppQueues: @unchecked Sendable {
    private var queues: [pid_t: DispatchQueue] = [:]
    private let lock = NSLock()

    /// Live AX calls give up after this long (D21: ≈ 250 ms, tune).
    public static func setTimeout(_ seconds: Float = 0.25) {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), seconds)
    }

    private var waitingActions: [pid_t: Int] = [:]

    public init() {}

    /// Actions jump ahead of reads (D74): a read checks this between elements and stops, so an action
    /// queued behind it waits at most one AX call instead of a whole read.
    public func actionQueued(_ pid: pid_t) { lock.lock(); waitingActions[pid, default: 0] += 1; lock.unlock() }
    public func actionStarted(_ pid: pid_t) {
        lock.lock(); waitingActions[pid] = max(0, (waitingActions[pid] ?? 1) - 1); lock.unlock()
    }
    public func actionWaiting(_ pid: pid_t) -> Bool { lock.lock(); defer { lock.unlock() }; return (waitingActions[pid] ?? 0) > 0 }

    public func queue(_ pid: pid_t) -> DispatchQueue {
        lock.lock(); defer { lock.unlock() }
        if let q = queues[pid] { return q }
        let q = DispatchQueue(label: "dev.macland.ax.\(pid)", qos: .userInitiated)
        queues[pid] = q
        return q
    }

    public func forget(_ pid: pid_t) { lock.lock(); queues[pid] = nil; lock.unlock() }
}

public enum Permissions {
    /// Whether this process may use the AX API; `prompt` shows the system dialog (D119).
    public static func accessibility(prompt: Bool) -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }
}
