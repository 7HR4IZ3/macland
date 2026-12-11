// Reads one window's AX tree into CNodes (D20, D10): one multi-attribute round trip per element,
// offscreen rows skipped (visible rows only, with a total count), empty wrapper groups collapsed,
// secure values never read. Runs on the app's serial queue (D21, D101).

import AppKit
import ApplicationServices
import Foundation
import MLProtocol

enum Attr {
    static let role = "AXRole", subrole = "AXSubrole", title = "AXTitle", description = "AXDescription"
    static let help = "AXHelp", value = "AXValue", identifier = "AXIdentifier", placeholder = "AXPlaceholderValue"
    static let position = "AXPosition", size = "AXSize", enabled = "AXEnabled", focused = "AXFocused"
    static let selected = "AXSelected", children = "AXChildren", minValue = "AXMinValue", maxValue = "AXMaxValue"
    static let expanded = "AXExpanded", disclosing = "AXDisclosing", disclosureLevel = "AXDisclosureLevel"
    static let rows = "AXRows", visibleRows = "AXVisibleRows", visibleChildren = "AXVisibleChildren"
    static let windows = "AXWindows", focusedWindow = "AXFocusedWindow", minimized = "AXMinimized"
    static let main = "AXMain", modal = "AXModal"
}

/// Counters for one read, used for the stale-app rule (D21) and for logging.
public struct ReadStats: Sendable {
    public var elements = 0
    public var calls = 0
    public var errors = 0
    public var timeouts = 0
    public var ms: Double = 0
    public var truncated = false
    /// Calls slower than 20 ms or failing (with ReadOptions.trace): what, role, ms, error.
    public var slow: [String] = []
    /// Text elements whose style was read (cache misses) and the time spent on them (D19).
    public var styleReads = 0
    public var styleMs: Double = 0
    /// The read stopped early because an action was waiting (D74); its result must not be used.
    public var aborted = false
    public init() {}
}

public struct ReadOptions: Sendable {
    public var maxElements = 4000
    public var maxDepth = 48
    public var maxTextLength = 10_000
    /// Containers with more children than this only get their visible children read (D10).
    public var virtualizeAbove = 30
    public var trace = false
    /// Read text styles (D15) through this per-window cache (D19); nil = structure only.
    public var styles: StyleCache?
    public var styleTable = TextStyleTable.shared
    /// Checked before each element: true stops the read (an action is waiting for this app, D74).
    public var shouldYield: (@Sendable () -> Bool)?
    /// For a subtree read: the visible area its root sits in (its scroll view or window), in screen points.
    public var clip: CGRect?
    /// A subtree read sees only part of the window, so it doesn't prune the style cache.
    public var subtree = false
    public init() {}
}

public final class AXReader {
    let opts: ReadOptions
    private(set) var stats = ReadStats()
    private var seen = Set<ElementRef>()

    static let attributes = [
        Attr.role, Attr.subrole, Attr.title, Attr.description, Attr.help, Attr.value, Attr.identifier,
        Attr.placeholder, Attr.position, Attr.size, Attr.enabled, Attr.focused, Attr.selected, Attr.children,
        Attr.minValue, Attr.maxValue, Attr.expanded, Attr.disclosing, Attr.disclosureLevel,
    ]

    /// Roles whose AX actions never matter to the client: skip the extra round trip (S1: halves the calls).
    static let noActionRoles: Set<String> = [
        "AXStaticText", "AXHeading", "AXImage", "AXScrollBar", "AXValueIndicator", "AXSplitter", "AXScrollArea",
        "AXSplitGroup", "AXTable", "AXOutline", "AXList", "AXColumn", "AXLayoutArea", "AXProgressIndicator", "AXBusyIndicator",
    ]

    /// Childless containers this big are probably custom-drawn and need pixels (D25).
    static let opaqueLeafRoles: Set<String> = ["AXGroup", "AXImage", "AXUnknown", "AXLayoutArea", "AXLayoutItem", "AXScrollArea", "AXSplitGroup", "AXWebArea"]

    public init(options: ReadOptions = ReadOptions()) { opts = options }

    /// Reads a window (or any element) and everything under it that's on screen.
    public static func read(_ element: AXUIElement, options: ReadOptions = ReadOptions()) -> (CNode, ReadStats) {
        let r = AXReader(options: options)
        let t0 = DispatchTime.now().uptimeNanoseconds
        let root = r.node(element, depth: 0, clip: options.clip) ?? CNode(kind: .window)
        r.stats.ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        if !options.subtree { options.styles?.endRead() }
        return (root, r.stats)
    }

    // MARK: AX calls

    private var currentRole = ""
    private func timed<T>(_ what: String, _ body: () -> (AXError, T)) -> (AXError, T) {
        guard opts.trace else { return body() }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let r = body()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        let failed = ![.success, .noValue, .attributeUnsupported].contains(r.0)
        if ms > 20 || failed { stats.slow.append(String(format: "%@ on %@: %.1f ms, error %d", what, currentRole, ms, r.0.rawValue)) }
        return r
    }

    private func track(_ err: AXError) {
        stats.calls += 1
        switch err {
        case .success, .noValue, .attributeUnsupported, .parameterizedAttributeUnsupported: break
        case .cannotComplete: stats.timeouts += 1; stats.errors += 1
        default: stats.errors += 1
        }
    }

    private func attributes(_ el: AXUIElement, _ names: [String]) -> [String: CFTypeRef] {
        let (err, array): (AXError, CFArray?) = timed("attributes") {
            var array: CFArray?
            return (AXUIElementCopyMultipleAttributeValues(el, names as CFArray, [], &array), array)
        }
        track(err)
        guard err == .success, let values = array as? [AnyObject] else { return [:] }
        var out: [String: CFTypeRef] = [:]
        for (i, v) in values.enumerated() where i < names.count && !AX.isError(v) { out[names[i]] = v }
        return out
    }

    private func attribute(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        let (err, v): (AXError, CFTypeRef?) = timed(name) {
            var v: CFTypeRef?
            return (AXUIElementCopyAttributeValue(el, name as CFString, &v), v)
        }
        track(err)
        return err == .success ? v : nil
    }

    private func actionNames(_ el: AXUIElement) -> [String] {
        let (err, names): (AXError, CFArray?) = timed("actions") {
            var names: CFArray?
            return (AXUIElementCopyActionNames(el, &names), names)
        }
        track(err)
        return err == .success ? (names as? [String]) ?? [] : []
    }

    // MARK: Tree

    private func node(_ el: AXUIElement, depth: Int, clip: CGRect?) -> CNode? {
        if stats.aborted { return nil }
        if let y = opts.shouldYield, y() { stats.aborted = true; return nil }
        let ref = ElementRef(el)
        guard seen.insert(ref).inserted else { return nil }   // some apps report cycles
        stats.elements += 1

        let a = attributes(el, Self.attributes)
        let role = a[Attr.role] as? String ?? "AXUnknown"
        currentRole = role
        let subrole = a[Attr.subrole] as? String
        var frame = CGRect.zero
        if let p = AX.point(a[Attr.position]), let s = AX.size(a[Attr.size]) { frame = CGRect(origin: p, size: s) }

        // Offscreen (outside the nearest scroll view or the window): skip, it isn't shown (D10).
        if let clip, depth > 0, frame.width > 0 || frame.height > 0, !frame.intersects(clip) { return nil }

        var allChildren = AX.elements(a[Attr.children]) ?? []
        let hasChildren = !allChildren.isEmpty
        let needsPixels = !hasChildren && frame.width * frame.height >= 64 * 64 && Self.opaqueLeafRoles.contains(role)
        var (kind, variant) = RoleMap.kind(role: role, subrole: subrole, hasChildren: hasChildren, needsPixels: needsPixels)
        if needsPixels { kind = .opaque }

        let n = CNode(kind: kind, frame: frame)
        n.ref = ref
        n.role = role
        n.variant = variant
        n.identifier = a[Attr.identifier] as? String
        let title = AX.clean(a[Attr.title], max: 500)
        n.hasTitle = title != nil
        n.label = title ?? AX.clean(a[Attr.description], max: 500)
        n.help = AX.clean(a[Attr.help], max: 500)
        n.placeholder = AX.clean(a[Attr.placeholder], max: 200)
        if AX.bool(a[Attr.enabled]) == false { n.flags.insert(.disabled) }
        if AX.bool(a[Attr.focused]) == true { n.flags.insert(.focused) }
        if AX.bool(a[Attr.selected]) == true { n.flags.insert(.selected) }
        if needsPixels { n.flags.insert(.needsPixels) }
        if let disclosing = AX.bool(a[Attr.disclosing]) ?? AX.bool(a[Attr.expanded]) {
            if disclosing { n.flags.insert(.expanded) }
            if kind == .row || kind == .disclosure { n.flags.insert(.expandable) }
        }
        if kind == .row, let level = (a[Attr.disclosureLevel] as? NSNumber)?.uint32Value { n.level = level }
        n.value = value(kind: kind, role: role, raw: a[Attr.value], min: a[Attr.minValue], max: a[Attr.maxValue], flags: &n.flags)
        if RoleMap.textKinds.contains(kind) { n.flags.insert(.editable) }
        if kind == .textArea { n.flags.insert(.multiline) }
        if kind == .secureField { n.flags.insert(.secure) }
        if let cache = opts.styles, Self.styledKinds.contains(kind), case .text(let text) = n.value, !text.isEmpty {
            let styled: StyledText?
            if let hit = cache.lookup(ref, text: text) { styled = hit } else {
                let t0 = DispatchTime.now().uptimeNanoseconds
                styled = readStyle(el, length: text.utf16.count)
                stats.styleReads += 1
                stats.styleMs += Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                cache.store(ref, text: text, styled)
            }
            if let styled { n.style = styled.style; n.runs = styled.runs }
        }

        var custom: [String] = []
        n.actions = RoleMap.actions(Self.noActionRoles.contains(role) ? [] : actionNames(el), kind: kind, custom: &custom)
        n.customActions = custom

        // Big containers: only what's on screen, plus the total row count (D10).
        if allChildren.count > opts.virtualizeAbove {
            if kind == .table || kind == .outline, let rows = AX.elements(attribute(el, Attr.rows)),
               let visible = AX.elements(attribute(el, Attr.visibleRows)) {
                n.totalRows = UInt32(rows.count)
                let rowSet = Set(rows.map(ElementRef.init)), visibleSet = Set(visible.map(ElementRef.init))
                allChildren = allChildren.filter { !rowSet.contains(ElementRef($0)) || visibleSet.contains(ElementRef($0)) }
            } else if let visible = AX.elements(attribute(el, Attr.visibleChildren)), !visible.isEmpty, visible.count < allChildren.count {
                if kind == .list { n.totalRows = UInt32(allChildren.count) }
                allChildren = visible
            }
        }

        var childClip = clip
        if kind == .scroll || kind == .window || kind == .modal { childClip = clip.map { $0.intersection(frame) } ?? frame }
        if depth < opts.maxDepth {
            for child in allChildren {
                if stats.aborted { break }
                if stats.elements >= opts.maxElements { stats.truncated = true; break }
                if let c = node(child, depth: depth + 1, clip: childClip) { n.children.append(c) }
            }
        }
        return Self.prune(n, isRoot: depth == 0)
    }

    static let styledKinds: Set<MLKind> = [.text, .textField, .textArea, .comboBox, .link]
    private lazy var defaultFG = StyleReader.defaultForeground()

    /// The element's text as an attributed string: by character range (native text), or by text markers
    /// for web and Electron text, which has no character count (S1).
    private func readStyle(_ el: AXUIElement, length: Int) -> StyledText? {
        var range = CFRange(location: 0, length: min(length, StyleReader.maxRange))
        var attributed: NSAttributedString?
        if let p = AXValueCreate(.cfRange, &range) { attributed = parameterized(el, "AXAttributedStringForRange", p) as? NSAttributedString }
        if attributed == nil || attributed!.length == 0,
           let markers = parameterized(el, "AXTextMarkerRangeForUIElement", el) {
            attributed = parameterized(el, "AXAttributedStringForTextMarkerRange", markers) as? NSAttributedString
        }
        guard let attributed else { return nil }
        return StyleReader.styled(attributed, table: opts.styleTable, defaultFG: defaultFG)
    }

    private func parameterized(_ el: AXUIElement, _ name: String, _ param: CFTypeRef) -> CFTypeRef? {
        let (err, v): (AXError, CFTypeRef?) = timed(name) {
            var v: CFTypeRef?
            return (AXUIElementCopyParameterizedAttributeValue(el, name as CFString, param, &v), v)
        }
        track(err)
        return err == .success ? v : nil
    }

    private func value(kind: MLKind, role: String, raw: CFTypeRef?, min: CFTypeRef?, max: CFTypeRef?, flags: inout NodeFlags) -> NodeValue {
        switch kind {
        case .secureField: return .none                       // never read or sent
        case .toggle, .radio:
            guard let n = raw as? NSNumber else { return .none }
            if n.intValue == 2 { flags.insert(.mixed) }
            if n.intValue == 1 { flags.insert(.checked) }
            return .on(n.intValue == 1)
        case .slider, .stepper, .progress:
            guard let n = raw as? NSNumber else { return .none }
            let v = n.doubleValue
            let lo = (min as? NSNumber)?.doubleValue ?? 0
            let hi = (max as? NSNumber)?.doubleValue ?? (v > 1 ? 100 : 1)
            return .num(value: v, min: lo, max: hi)
        case .text, .textField, .textArea, .comboBox, .link, .popup, .cell, .menuItem:
            if let s = raw as? String {
                let t = s.count > opts.maxTextLength ? String(s.prefix(opts.maxTextLength)) : s
                return kind == .text || RoleMap.textKinds.contains(kind) || !t.isEmpty ? .text(t) : .none
            }
            if let s = raw as? NSAttributedString { return .text(String(s.string.prefix(opts.maxTextLength))) }
            return .none
        default:
            return .none
        }
    }

    /// Host-side pruning (D10): collapse unlabeled single-child wrapper groups, drop empty ones.
    static func prune(_ n: CNode, isRoot: Bool) -> CNode? {
        guard !isRoot, n.kind == .group, n.label == nil, n.actions.isEmpty, n.flags.subtracting([.disabled]).isEmpty, n.customActions.isEmpty else { return n }
        if n.children.isEmpty { return nil }
        if n.children.count == 1 { return n.children[0] }
        return n
    }
}

/// Small AX value helpers.
enum AX {
    static func isError(_ v: AnyObject) -> Bool {
        CFGetTypeID(v) == AXValueGetTypeID() && AXValueGetType(v as! AXValue) == .axError
    }
    static func element(_ v: CFTypeRef?) -> AXUIElement? {
        guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func elements(_ v: CFTypeRef?) -> [AXUIElement]? { v as? [AXUIElement] }
    static func point(_ v: CFTypeRef?) -> CGPoint? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }
    static func size(_ v: CFTypeRef?) -> CGSize? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }
    static func bool(_ v: CFTypeRef?) -> Bool? { (v as? NSNumber)?.boolValue }
    static func clean(_ v: CFTypeRef?, max: Int) -> String? {
        guard let s = v as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        return t.count > max ? String(t.prefix(max)) + "…" : t
    }
}
