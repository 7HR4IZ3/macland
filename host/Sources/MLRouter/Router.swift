// Performs one action on the element behind a node (D70–D73, docs/action-router.md). Runs on the app's
// serial queue (D74). AX actions first; value sets for text, toggles and sliders; the window's own
// buttons and attributes for window actions. Synthesized events (D72) come later; until then the answer
// is `unsupported` rather than a guess.

import ApplicationServices
import Foundation
import MLCapture
import MLProtocol

public enum Router {
    public struct Result {
        public var status: MLAckStatus
        public var reason: String
        public init(_ status: MLAckStatus, _ reason: String = "") { self.status = status; self.reason = reason }
        public static let ok = Result(.ok)
    }

    /// Presses can block while the app handles them (Calculator's All Clear took > 250 ms), so actions
    /// get longer than the 250 ms read timeout (D21) before they count as busy.
    public static let actionTimeout: Float = 1.0

    public static func perform(_ a: MLAction, on node: CNode, window: AXUIElement?) -> Result {
        guard let el = node.ref?.element else { return Result(.targetGone, "no element") }
        AXUIElementSetMessagingTimeout(el, actionTimeout)
        if let window { AXUIElementSetMessagingTimeout(window, actionTimeout) }
        if node.flags.contains(.disabled) { return Result(.unsupported, "disabled") }
        switch a.type {
        case .press, .open:
            if node.kind == .toggle || node.kind == .radio || node.actions.contains(.press) { return action(el, "AXPress") }
            if node.actions.contains(.pick) { return action(el, "AXPick") }
            if node.kind == .row || node.kind == .cell || node.kind == .tab { return select(el, node) }
            return action(el, "AXPress")
        case .select:
            return select(el, node)
        case .focus:
            return set(el, "AXFocused", kCFBooleanTrue)
        case .setValue:
            switch a.arg {
            case .text(let t)?:
                guard node.kind != .secureField || !t.isEmpty else { return Result(.unsupported) }
                return set(el, "AXValue", t as CFString)
            case .on(let on)?:
                // Toggles don't take a value set reliably; press when the state differs.
                if case .on(let current) = node.value, current == on { return .ok }
                return action(el, "AXPress")
            case .number(let n)?:
                return set(el, "AXValue", n as CFNumber)
            default:
                return Result(.unsupported, "set value needs an argument")
            }
        case .typeText:
            guard case .text(let t)? = a.arg else { return Result(.unsupported) }
            // Setting the selected text inserts at the caret (replacing any selection), like typing.
            let r = set(el, "AXSelectedText", t as CFString)
            if r.status == .ok { return r }
            if case .text(let old) = node.value { return set(el, "AXValue", (old + t) as CFString) }
            return set(el, "AXValue", t as CFString)
        case .editText:
            guard case .edit(let e)? = a.arg else { return Result(.unsupported) }
            var units: [UInt16] = []
            if case .text(let old) = node.value { units = Array(old.utf16) }
            let o = Int(e.offset), d = Int(e.deleteCount)
            guard o + d <= units.count else { return Result(.error, "edit out of range") }
            units.replaceSubrange(o..<o + d, with: Array(e.insert.utf16))
            return set(el, "AXValue", String(decoding: units, as: UTF16.self) as CFString)
        case .increment: return action(el, "AXIncrement")
        case .decrement: return action(el, "AXDecrement")
        case .showMenu: return action(el, "AXShowMenu")
        case .confirm: return action(el, "AXConfirm")
        case .cancel: return action(el, "AXCancel")
        case .custom:
            guard case .text(let name)? = a.arg, node.customActions.contains(name) else { return Result(.unsupported, "unknown custom action") }
            return action(el, name)
        case .scroll:
            guard case .scroll(let s)? = a.arg, case .fraction(let f)? = s.by else { return Result(.unsupported, "scrolling by points needs synthesized events") }
            return scroll(el, to: f)
        case .closeWindow: return windowButton(window, "AXCloseButton")
        case .minimizeWindow:
            guard let window else { return Result(.targetGone) }
            return set(window, "AXMinimized", kCFBooleanTrue)
        case .raiseWindow:
            guard let window else { return Result(.targetGone) }
            return action(window, "AXRaise")
        default:
            return Result(.unsupported, "\(a.type)")
        }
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
