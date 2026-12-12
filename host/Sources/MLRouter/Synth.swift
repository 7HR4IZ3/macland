// Synthesized events, the router's last resort (D71–D72, docs/action-router.md §3). Only on visible,
// unobstructed elements: the window is raised first and the point must not be covered by another
// window. Every event carries our tag (event source user data) so the headset input tap (D67) can
// ignore it, and the real cursor goes back where it was. Callers log every use.

import ApplicationServices
import CoreGraphics
import Foundation

public enum Synth {
    /// Event source user data on every event we post ("MLND").
    public static let tag: Int64 = 0x4D4C_4E44

    public enum Failure: Error, CustomStringConvertible {
        case offScreen, covered, noEvent
        public var description: String {
            switch self {
            case .offScreen: return "the element isn't on screen"
            case .covered: return "another window covers the element"
            case .noEvent: return "couldn't make the event"
            }
        }
    }

    // MARK: Visibility

    /// Raises the window and brings its app to the front (D73: fallbacks may), through AX:
    /// NSRunningApplication.activate() waits about a second in a process without an AppKit run loop.
    public static func bringForward(window: AXUIElement?, pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var front: CFTypeRef?
        let already = AXUIElementCopyAttributeValue(app, "AXFrontmost" as CFString, &front) == .success && (front as? Bool) == true
        if let window {
            AXUIElementSetAttributeValue(window, "AXMain" as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window, "AXRaise" as CFString)
        }
        if !already { AXUIElementSetAttributeValue(app, "AXFrontmost" as CFString, kCFBooleanTrue) }
        usleep(already ? 15_000 : 80_000)   // let the window server reorder
    }

    /// Whether `point` (global screen points, top-left origin) shows `windowID` rather than another window.
    public static func visible(_ point: CGPoint, windowID: CGWindowID) -> Result<Void, Failure> {
        var displays: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 0, nil, &displays) == .success, displays > 0 else { return .failure(.offScreen) }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return .failure(.offScreen)
        }
        // Front to back: anything before our window that contains the point covers it.
        for w in list {
            guard let id = w[kCGWindowNumber as String] as? CGWindowID else { continue }
            if id == windowID { return .success(()) }
            let alpha = w[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0.05, let b = w[kCGWindowBounds as String], let r = CGRect(dictionaryRepresentation: b as! CFDictionary) else { continue }
            if r.contains(point) { return .failure(.covered) }
        }
        return .failure(.offScreen)   // not on screen at all (minimized, another Space)
    }

    // MARK: Events

    static func source() -> CGEventSource? {
        let s = CGEventSource(stateID: .privateState)
        s?.userData = tag
        return s
    }

    static func post(_ e: CGEvent?) throws {
        guard let e else { throw Failure.noEvent }
        e.setIntegerValueField(.eventSourceUserData, value: tag)
        e.post(tap: .cghidEventTap)
    }

    /// Runs `body` with the cursor parked at `point`, then puts the real cursor back.
    static func withCursor(at point: CGPoint, _ body: () throws -> Void) throws {
        let saved = CGEvent(source: nil)?.location
        defer { if let saved { CGWarpMouseCursorPosition(saved); CGAssociateMouseAndMouseCursorPosition(1) } }
        try post(CGEvent(mouseEventSource: source(), mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
        try body()
        usleep(20_000)   // let the app take the events before the cursor moves away
    }

    /// A click (count 2 = double click) or right click at `point`.
    /// `state` is the first click's number: 2 makes a lone click the second of a double click.
    public static func click(at point: CGPoint, count: Int = 1, right: Bool = false, state: Int = 1) throws {
        let (down, up, button): (CGEventType, CGEventType, CGMouseButton) = right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        try withCursor(at: point) {
            for n in 1...max(1, count) {
                for type in [down, up] {
                    let e = CGEvent(mouseEventSource: source(), mouseType: type, mouseCursorPosition: point, mouseButton: button)
                    e?.setIntegerValueField(.mouseEventClickState, value: Int64(state + n - 1))
                    try post(e)
                }
            }
        }
    }

    /// Scrolls by points (positive y = content moves up, i.e. scroll down) with the cursor at `point`.
    public static func scroll(at point: CGPoint, dx: Int32, dy: Int32) throws {
        try withCursor(at: point) {
            try post(CGEvent(scrollWheelEvent2Source: source(), units: .pixel, wheelCount: 2, wheel1: -dy, wheel2: -dx, wheel3: 0))
        }
    }

    /// Types text as Unicode keystrokes into whatever has keyboard focus (secure fields, D77).
    public static func type(_ text: String) throws {
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            // Keyboard events carry at most 20 UTF-16 units; don't split a surrogate pair.
            var n = min(20, units.count - i)
            if n < units.count - i, UTF16.isLeadSurrogate(units[i + n - 1]) { n -= 1 }
            let chunk = Array(units[i..<i + n])
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source(), virtualKey: 0, keyDown: down)
                chunk.withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: n, unicodeString: $0.baseAddress) }
                try post(e)
            }
            i += n
        }
    }

    /// Like `type`, one character per event, and Return, Tab, Delete, Escape and the arrows (U+F700–F703, AppKit's function-key
    /// characters) are sent as their keys, so they work in any app (typing into pixel regions, D138).
    public static func keys(_ text: String) throws {
        let codes: [Unicode.Scalar: CGKeyCode] = ["\n": 36, "\r": 36, "\t": 48, "\u{8}": 51, "\u{7f}": 117, "\u{1b}": 53,
                                                  "\u{F700}": 126, "\u{F701}": 125, "\u{F702}": 123, "\u{F703}": 124]
        // One event per character, like a keyboard: apps that handle keys (Calculator, games, web pages'
        // key handlers) take only the first character of a longer event.
        for ch in text {
            if ch.unicodeScalars.count == 1, let code = codes[ch.unicodeScalars.first!] { try key(code, flags: []) }
            else { try type(String(ch)) }
        }
    }

    /// A window's frame in screen points, from the window server (current, unlike the 1 s window list).
    public static func windowBounds(_ id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let b = list.first?[kCGWindowBounds as String] else { return nil }
        return CGRect(dictionaryRepresentation: b as! CFDictionary)
    }

    /// A key with modifiers, e.g. ⌘W (key 13) or ⌘A (key 0).
    public static func key(_ code: CGKeyCode, flags: CGEventFlags = .maskCommand) throws {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source(), virtualKey: code, keyDown: down)
            e?.flags = flags
            try post(e)
        }
    }

    public enum Key {
        public static let a: CGKeyCode = 0
        public static let w: CGKeyCode = 13
        public static let m: CGKeyCode = 46
    }
}
