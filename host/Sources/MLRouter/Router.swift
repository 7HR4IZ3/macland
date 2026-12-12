// Performs one action on the element behind a node (D70–D73, docs/action-router.md). Runs on the app's
// serial queue (D74). AX actions first; value sets for text, toggles and sliders; the window's own
// buttons and attributes for window actions; synthesized events last, on visible, unobstructed elements
// only (D72, Synth). Destructive labels need the phone's confirmation (D77).

import ApplicationServices
import Foundation
import MLCapture
import MLProtocol

public enum Router {
    public struct Result {
        public var status: MLAckStatus
        public var reason: String
        /// The synthesized-event fallback that did it, if any (logged, D72).
        public var fallback: String?
        public init(_ status: MLAckStatus, _ reason: String = "", fallback: String? = nil) { self.status = status; self.reason = reason; self.fallback = fallback }
        public static let ok = Result(.ok)
        /// Worth trying the next way: the element doesn't do this, or the app said no.
        var tryNext: Bool { status == .unsupported || status == .error }
    }

    /// The element's window and app, for fallbacks that need them.
    public struct Target {
        public var window: AXUIElement?
        public var windowID: CGWindowID
        public var pid: pid_t
        public init(window: AXUIElement?, windowID: CGWindowID, pid: pid_t) { self.window = window; self.windowID = windowID; self.pid = pid }
    }

    /// Presses can block while the app handles them (Calculator's All Clear took > 250 ms), so actions
    /// get longer than the 250 ms read timeout (D21) before they count as busy.
    public static let actionTimeout: Float = 1.0

    /// Synthesized events can be turned off (tests, or a user who doesn't want the cursor borrowed).
    nonisolated(unsafe) public static var allowSynthesized = true
    /// Debugging the fallbacks: skip the AX steps of presses (`ML_FORCE_SYNTH=1`).
    static let forceSynthesized = ProcessInfo.processInfo.environment["ML_FORCE_SYNTH"] != nil

    public static func perform(_ a: MLAction, on node: CNode, in t: Target) -> Result {
        if a.type == .pointer { return pointer(a, t) }
        guard let el = node.ref?.element else { return Result(.targetGone, "no element") }
        AXUIElementSetMessagingTimeout(el, actionTimeout)
        if let w = t.window { AXUIElementSetMessagingTimeout(w, actionTimeout) }
        if node.flags.contains(.disabled) { return Result(.unsupported, "disabled") }
        if Safety.triggers(a.type), !a.confirmed, Safety.isDestructive(node.label) {
            return Result(.needsConfirm, "destructive")   // the phone asks, then sends it again confirmed (D60)
        }
        let secure = node.kind == .secureField
        switch a.type {
        case .press:
            if forceSynthesized { return synth("click", node, t) { try Synth.click(at: $0) } }
            var steps: [() -> Result] = []
            if node.kind == .row || node.kind == .cell || node.kind == .tab { steps.append { select(el, node) } }
            if node.actions.contains(.pick) && !node.actions.contains(.press) { steps.append { action(el, "AXPick") } }
            steps.append { action(el, "AXPress") }
            steps.append { action(el, "AXConfirm") }
            steps.append { synth("click", node, t) { try Synth.click(at: $0) } }
            return first(steps)
        case .open:
            return first([{ action(el, "AXOpen") },
                          { node.kind == .row || node.kind == .cell ? Result(.unsupported) : action(el, "AXPress") },
                          { synth("double click", node, t) { try Synth.click(at: $0, count: 2) } }])
        case .select:
            return first([{ select(el, node) }, { synth("click", node, t) { try Synth.click(at: $0) } }])
        case .focus:
            let r = first([{ set(el, "AXFocused", kCFBooleanTrue) }, { synth("click", node, t) { try Synth.click(at: $0) } }])
            // Typing needs the app in front (D73): only text focus activates it.
            if r.status == .ok, r.fallback == nil, isText(node) { Synth.bringForward(window: t.window, pid: t.pid) }
            return r
        case .setValue:
            switch a.arg {
            case .text(let text)?:
                // Secure fields take keystrokes only (D77): select what's there and type over it.
                if secure { return keystrokes(text, into: el, node: node, t, replace: true) }
                return set(el, "AXValue", text as CFString)
            case .on(let on)?:
                // Toggles don't take a value set reliably; press when the state differs.
                if case .on(let current) = node.value, current == on { return .ok }
                return first([{ action(el, "AXPress") }, { synth("click", node, t) { try Synth.click(at: $0) } }])
            case .number(let n)?:
                return set(el, "AXValue", n as CFNumber)
            default:
                return Result(.unsupported, "set value needs an argument")
            }
        case .typeText:
            guard case .text(let text)? = a.arg else { return Result(.unsupported) }
            // Typing at the window: keystrokes to whatever has focus, e.g. after a pointer click into a
            // pixel region (web content) that has no text field in the tree.
            if node.kind == .window { return windowKeys(text, t) }
            if secure { return keystrokes(text, into: el, node: node, t, replace: false) }
            // Setting the selected text inserts at the caret (replacing any selection), like typing.
            return first([{ set(el, "AXSelectedText", text as CFString) },
                          { if case .text(let old) = node.value { return set(el, "AXValue", (old + text) as CFString) }; return set(el, "AXValue", text as CFString) },
                          { keystrokes(text, into: el, node: node, t, replace: false) }])
        case .editText:
            guard case .edit(let e)? = a.arg else { return Result(.unsupported) }
            if secure { return Result(.unsupported, "secure fields take keystrokes only") }
            var units: [UInt16] = []
            if case .text(let old) = node.value { units = Array(old.utf16) }
            let o = Int(e.offset), d = Int(e.deleteCount)
            guard o + d <= units.count else { return Result(.error, "edit out of range") }
            units.replaceSubrange(o..<o + d, with: Array(e.insert.utf16))
            return set(el, "AXValue", String(decoding: units, as: UTF16.self) as CFString)
        case .increment: return action(el, "AXIncrement")
        case .decrement: return action(el, "AXDecrement")
        case .showMenu:
            return first([{ action(el, "AXShowMenu") }, { synth("right click", node, t) { try Synth.click(at: $0, right: true) } }])
        case .confirm: return action(el, "AXConfirm")
        case .cancel: return action(el, "AXCancel")
        case .custom:
            guard case .text(let name)? = a.arg, node.customActions.contains(name) else { return Result(.unsupported, "unknown custom action") }
            return action(el, name)
        case .scroll:
            guard case .scroll(let sc)? = a.arg else { return Result(.unsupported) }
            switch sc.by {
            case .fraction(let f)?:
                return scroll(el, to: f)
            case .points(let p)?:
                return synth("scroll wheel", node, t) { try Synth.scroll(at: $0, dx: Int32(p.dx), dy: Int32(p.dy)) }
            default:
                return Result(.unsupported, "scroll needs an amount")
            }
        case .closeWindow:
            return first([{ windowButton(t.window, "AXCloseButton") }, { shortcut("⌘W", Synth.Key.w, t) }])
        case .minimizeWindow:
            guard let w = t.window else { return Result(.targetGone) }
            return first([{ set(w, "AXMinimized", kCFBooleanTrue) }, { shortcut("⌘M", Synth.Key.m, t) }])
        case .raiseWindow:
            guard let w = t.window else { return Result(.targetGone) }
            return action(w, "AXRaise")
        default:
            return Result(.unsupported, "\(a.type)")
        }
    }

    /// Clicks at a point in the window (pixel mode, D138): for regions with no control in the tree. Same
    /// rules as the other synthesized events (D72): window raised first, the point must be visible.
    static func pointer(_ a: MLAction, _ t: Target) -> Result {
        guard allowSynthesized else { return Result(.unsupported, "synthesized events are off") }
        guard case .pointer(let p)? = a.arg else { return Result(.unsupported, "pointer needs a point") }
        guard let f = Synth.windowBounds(t.windowID) else { return Result(.targetGone, "window not on screen") }
        guard p.x >= 0, p.y >= 0, CGFloat(p.x) <= f.width, CGFloat(p.y) <= f.height else { return Result(.unsupported, "outside the window") }
        let pt = CGPoint(x: f.minX + CGFloat(p.x), y: f.minY + CGFloat(p.y))
        Synth.bringForward(window: t.window, pid: t.pid)
        if case .failure(let e) = Synth.visible(pt, windowID: t.windowID) { return Result(.unsupported, "pointer: \(e)") }
        do {
            switch p.phase {
            case .click: try Synth.click(at: pt, state: clicks.next(t.windowID, pt))
            case .doubleClick: try Synth.click(at: pt, count: 2)
            case .rightClick: try Synth.click(at: pt, right: true)
            default: return Result(.unsupported, "pointer \(p.phase) isn't supported yet")
            }
        } catch { return Result(.error, "pointer: \(error)") }
        return .ok
    }

    /// Clicks at the same spot in quick succession count up (2 = double click), as with a real mouse:
    /// synthesized events don't get counted by the system.
    final class ClickCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var last: (window: CGWindowID, at: CGPoint, time: Date, count: Int)?
        func next(_ window: CGWindowID, _ p: CGPoint) -> Int {
            lock.lock(); defer { lock.unlock() }
            var n = 1
            if let l = last, l.window == window, abs(l.at.x - p.x) <= 4, abs(l.at.y - p.y) <= 4, Date().timeIntervalSince(l.time) < 0.5 { n = l.count + 1 }
            last = (window, p, Date(), n)
            return n
        }
    }
    static let clicks = ClickCounter()

    static func windowKeys(_ text: String, _ t: Target) -> Result {
        guard allowSynthesized else { return Result(.unsupported, "synthesized events are off") }
        Synth.bringForward(window: t.window, pid: t.pid)
        do { try Synth.keys(text) } catch { return Result(.error, "keys: \(error)") }
        return .ok
    }

    /// The first step that works; otherwise the last answer. A gone element stops the chain.
    static func first(_ steps: [() -> Result]) -> Result {
        var last = Result(.unsupported)
        for step in steps {
            let r = step()
            if !r.tryNext { return r }
            if r.status == .error || last.status == .unsupported { last = r }
        }
        return last
    }

    static func isText(_ n: CNode) -> Bool { n.kind == .textField || n.kind == .textArea || n.kind == .secureField }

    /// A synthesized event at the element's centre, after raising its window (D72).
    static func synth(_ what: String, _ node: CNode, _ t: Target, _ body: (CGPoint) throws -> Void) -> Result {
        guard allowSynthesized else { return Result(.unsupported, "synthesized events are off") }
        guard node.frame.width >= 1, node.frame.height >= 1 else { return Result(.unsupported, "\(what): the element has no frame") }
        let p = CGPoint(x: node.frame.midX, y: node.frame.midY)
        Synth.bringForward(window: t.window, pid: t.pid)
        if case .failure(let f) = Synth.visible(p, windowID: t.windowID) { return Result(.unsupported, "\(what): \(f)") }
        do { try body(p) } catch { return Result(.error, "\(what): \(error)") }
        return Result(.ok, fallback: what)
    }

    /// Focus the field, bring the app forward, optionally select all, then type (secure fields, D77).
    static func keystrokes(_ text: String, into el: AXUIElement, node: CNode, _ t: Target, replace: Bool) -> Result {
        guard allowSynthesized else { return Result(.unsupported, "synthesized events are off") }
        let focused = set(el, "AXFocused", kCFBooleanTrue)
        if focused.status != .ok {
            let c = synth("click", node, t) { try Synth.click(at: $0) }
            if c.status != .ok { return c }
        } else {
            Synth.bringForward(window: t.window, pid: t.pid)
        }
        do {
            if replace { try Synth.key(Synth.Key.a) }
            try Synth.type(text)
        } catch { return Result(.error, "keystrokes: \(error)") }
        return Result(.ok, fallback: "keystrokes")
    }

    static func shortcut(_ name: String, _ key: CGKeyCode, _ t: Target) -> Result {
        guard allowSynthesized else { return Result(.unsupported, "synthesized events are off") }
        Synth.bringForward(window: t.window, pid: t.pid)
        do { try Synth.key(key) } catch { return Result(.error, "\(name): \(error)") }
        return Result(.ok, fallback: name)
    }

    // MARK: AX

    static func status(_ err: AXError) -> Result {
        switch err {
        case .success: return .ok
        case .invalidUIElement: return Result(.targetGone, "element is gone")
        // The app didn't answer within actionTimeout. The action usually still happens (Calculator's
        // All Clear), and the next patch shows the real state either way, so this isn't reported as busy.
        case .cannotComplete: return Result(.ok, "app slow to answer; the result follows in patches")
        case .actionUnsupported, .attributeUnsupported, .illegalArgument: return Result(.unsupported, "AX error \(err.rawValue)")
        default: return Result(.error, "AX error \(err.rawValue)")
        }
    }

    static func action(_ el: AXUIElement, _ name: String) -> Result { status(AXUIElementPerformAction(el, name as CFString)) }

    static func set(_ el: AXUIElement, _ attr: String, _ value: CFTypeRef) -> Result {
        status(AXUIElementSetAttributeValue(el, attr as CFString, value))
    }

    /// Rows and cells: select through AXSelected; tabs and others: press.
    static func select(_ el: AXUIElement, _ node: CNode) -> Result {
        let r = set(el, "AXSelected", kCFBooleanTrue)
        return r.status == .ok ? r : action(el, "AXPress")
    }

    /// Absolute scroll through the scroll area's scroll bars (0–1).
    static func scroll(_ el: AXUIElement, to f: MLFraction) -> Result {
        var did = false
        for (attr, v) in [("AXVerticalScrollBar", f.y), ("AXHorizontalScrollBar", f.x)] {
            var bar: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, attr as CFString, &bar) == .success, let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() {
                if AXUIElementSetAttributeValue(bar as! AXUIElement, "AXValue" as CFString, Double(v) as CFNumber) == .success { did = true }
            }
        }
        return did ? .ok : Result(.unsupported, "no scroll bars")
    }

    static func windowButton(_ window: AXUIElement?, _ attr: String) -> Result {
        guard let window else { return Result(.targetGone) }
        var b: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, attr as CFString, &b) == .success, let b, CFGetTypeID(b) == AXUIElementGetTypeID() else {
            return Result(.unsupported, "window has no \(attr)")
        }
        return action(b as! AXUIElement, "AXPress")
    }
}
