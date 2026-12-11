// AX notifications per app (D22) on one dedicated run-loop thread. S1 found them sparse (Notes sends
// nothing), so they only make updates faster: each one names an element whose subtree the host re-reads,
// and the slow background check catches the rest.

import ApplicationServices
import Foundation

public final class AppObservers: @unchecked Sendable {
    static let notifications = [
        "AXValueChanged", "AXUIElementDestroyed", "AXCreated", "AXFocusedUIElementChanged",
        "AXSelectedChildrenChanged", "AXSelectedRowsChanged", "AXSelectedTextChanged", "AXTitleChanged",
        "AXLayoutChanged", "AXRowCountChanged", "AXWindowMoved", "AXWindowResized", "AXMenuOpened", "AXMenuClosed",
    ]

    /// Called on the observer thread with the app's pid, the element and the notification.
    private let onChange: @Sendable (pid_t, ElementRef, String) -> Void
    private var observers: [pid_t: AXObserver] = [:]
    private var boxes: [pid_t: Box] = [:]   // keeps each callback's context alive while its observer is
    private var runLoop: CFRunLoop?
    private let ready = DispatchSemaphore(value: 0)
    private let lock = NSLock()

    public init(onChange: @escaping @Sendable (pid_t, ElementRef, String) -> Void) {
        self.onChange = onChange
        let t = Thread { [weak self] in
            self?.runLoop = CFRunLoopGetCurrent()
            self?.ready.signal()
            // Keep the run loop alive with a port even before the first observer.
            RunLoop.current.add(NSMachPort(), forMode: .default)
            RunLoop.current.run()
        }
        t.name = "dev.macland.ax-observers"
        t.start()
        ready.wait()
    }

    /// Starts watching an app (idempotent).
    public func watch(_ pid: pid_t) {
        lock.lock(); defer { lock.unlock() }
        guard observers[pid] == nil, let runLoop else { return }
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let box = Unmanaged<Box>.fromOpaque(refcon).takeUnretainedValue()
            box.fire(ElementRef(element), notification as String)
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let box = Box { [onChange] el, name in onChange(pid, el, name) }
        let refcon = Unmanaged.passUnretained(box).toOpaque()
        boxes[pid] = box
        let app = AXUIElementCreateApplication(pid)
        for n in Self.notifications { AXObserverAddNotification(obs, app, n as CFString, refcon) }
        CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(obs), .defaultMode)
        CFRunLoopWakeUp(runLoop)
        observers[pid] = obs
    }

    public func unwatch(_ pid: pid_t) {
        lock.lock(); defer { lock.unlock() }
        guard let obs = observers.removeValue(forKey: pid), let runLoop else { return }
        CFRunLoopRemoveSource(runLoop, AXObserverGetRunLoopSource(obs), .defaultMode)
        // Release the context on the observer thread, after any callback already queued there.
        let box = boxes.removeValue(forKey: pid)
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { _ = box }
        CFRunLoopWakeUp(runLoop)
    }

    private final class Box {
        let fire: (ElementRef, String) -> Void
        init(_ fire: @escaping (ElementRef, String) -> Void) { self.fire = fire }
    }
}
