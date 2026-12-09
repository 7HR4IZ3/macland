import AppKit
import ApplicationServices
import Foundation

let defaultNotifications = [
    "AXFocusedUIElementChanged", "AXFocusedWindowChanged", "AXMainWindowChanged",
    "AXWindowCreated", "AXWindowMoved", "AXWindowResized",
    "AXWindowMiniaturized", "AXWindowDeminiaturized",
    "AXCreated", "AXUIElementDestroyed",
    "AXValueChanged", "AXTitleChanged",
    "AXSelectedChildrenChanged", "AXSelectedRowsChanged", "AXSelectedTextChanged",
    "AXRowCountChanged", "AXLayoutChanged", "AXElementBusyChanged",
    "AXMenuOpened", "AXMenuClosed",
    "AXApplicationActivated", "AXApplicationDeactivated",
]

// Globals, because an AXObserver callback is a C function pointer and can't capture context.
var watchCounts: [String: Int] = [:]
var watchStart = DispatchTime.now()
var watchQuiet = false

let watchCallback: AXObserverCallback = { _, element, notification, _ in
    let name = notification as String
    watchCounts[name, default: 0] += 1
    if watchQuiet { return }

    var roleRef: CFTypeRef?
    var titleRef: CFTypeRef?
    AXUIElementCopyAttributeValue(element, "AXRole" as CFString, &roleRef)
    AXUIElementCopyAttributeValue(element, "AXTitle" as CFString, &titleRef)
    let role = (roleRef as? String) ?? "?"
    let title = (titleRef as? String).flatMap { clip($0, max: 60) } ?? ""
    let seconds = Double(DispatchTime.now().uptimeNanoseconds &- watchStart.uptimeNanoseconds) / 1e9
    let time = String(format: "%8.3f", seconds)
    let padded = name.padding(toLength: 28, withPad: " ", startingAt: 0)
    print("\(time)s  \(padded)  \(role)\(title.isEmpty ? "" : "  \"\(title)\"")")
}

func runWatch(_ app: NSRunningApplication, seconds: Double, quiet: Bool) {
    var observerRef: AXObserver?
    let createErr = AXObserverCreate(app.processIdentifier, watchCallback, &observerRef)
    guard createErr == .success, let observer = observerRef else {
        eprint("Could not create an AX observer: \(axErrorName(createErr))")
        exit(1)
    }

    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    var unsupported: [String] = []
    for name in defaultNotifications {
        let err = AXObserverAddNotification(observer, appElement, name as CFString, nil)
        if err != .success { unsupported.append("\(name) (\(axErrorName(err)))") }
    }
    if !unsupported.isEmpty {
        eprint("Not registered: \(unsupported.joined(separator: ", "))")
    }

    CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)

    signal(SIGINT, SIG_IGN)
    let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sigint.setEventHandler { CFRunLoopStop(CFRunLoopGetMain()) }
    sigint.resume()

    if seconds > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { CFRunLoopStop(CFRunLoopGetMain()) }
    }

    watchQuiet = quiet
    watchStart = DispatchTime.now()
    let limit = seconds > 0 ? "for \(Int(seconds)) s" : "until Ctrl-C"
    eprint("Watching \(app.localizedName ?? "app") \(limit). Use the app now…")
    CFRunLoopRun()

    let elapsed = Double(DispatchTime.now().uptimeNanoseconds &- watchStart.uptimeNanoseconds) / 1e9
    print("\nNotification counts over \(String(format: "%.1f", elapsed)) s:")
    for (name, count) in watchCounts.sorted(by: { $0.value > $1.value }) {
        print("  \(name.padding(toLength: 28, withPad: " ", startingAt: 0))  \(count)")
    }
    let silent = defaultNotifications.filter { watchCounts[$0] == nil }
    if !silent.isEmpty {
        print("  never fired: \(silent.joined(separator: ", "))")
    }
}
