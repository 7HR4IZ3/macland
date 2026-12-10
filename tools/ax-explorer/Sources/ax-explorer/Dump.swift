import AppKit
import ApplicationServices
import Foundation

// MARK: - Output model

struct AXNode: Codable {
    var role: String
    var subrole: String? = nil
    var title: String? = nil
    var label: String? = nil          // AXDescription
    var help: String? = nil
    var value: String? = nil          // never recorded for secure text fields
    var identifier: String? = nil
    var placeholder: String? = nil
    var frame: [Double]? = nil        // x, y, width, height in screen points
    var disabled: Bool? = nil         // only present when the element is disabled
    var focused: Bool? = nil          // only present when true
    var selected: Bool? = nil         // only present when true
    var actions: [String]? = nil
    var childCount: Int = 0
    var omittedChildren: Int? = nil   // skipped by --visible-only, --max-depth or --max-elements
    var repeatedChildren: Int? = nil  // children already seen in this tree (cycles / shared nodes), not walked again
    var needsPixels: Bool? = nil      // large leaf with no semantic content
    var style: TextStyle? = nil       // with --styles, text elements only
    var children: [AXNode]? = nil
}

struct TextStyle: Codable {
    var font: String? = nil           // PostScript name, e.g. "SFPro-Regular"
    var family: String? = nil
    var size: Double? = nil           // points
    var color: String? = nil          // "#RRGGBBAA", sRGB
    var background: String? = nil
    var runs: Int = 0                 // style runs in the sampled range

    var key: String { "\(font ?? "")|\(size ?? 0)|\(color ?? "")|\(background ?? "")" }
}

struct WindowDump: Codable {
    var title: String?
    var frame: [Double]?
    var elements: Int
    var maxDepth: Int
    var readMs: Double
    var needsPixelsRegions: Int
    var needsPixelsAreaRatio: Double?
    var styledElements: Int?
    var uniqueStyles: Int?
    var styleMs: Double?
    var repeatedElements: Int
    var tree: AXNode
}

struct Totals: Codable {
    var elements: Int
    var readMs: Double
    var axCalls: Int
    var axTimeMs: Double
    var axErrors: Int
    var axTimeouts: Int
    var needsPixelsRegions: Int
    var styledElements: Int?
    var uniqueStyles: Int?
    var styleMs: Double?
    var repeatedElements: Int
    var roleCounts: [String: Int]
}

struct AppDump: Codable {
    var app: String
    var bundleId: String?
    var pid: Int32
    var capturedAt: String
    var options: [String: String]
    var enableFlags: [String: String]?
    var totals: Totals
    var windows: [WindowDump]
    var menuBar: WindowDump?
}

// MARK: - Options

struct DumpOptions {
    var maxDepth = 64
    var maxElements = 20_000
    var visibleOnly = false
    var includeValues = true
    var includeActions = true
    var includeMenuBar = false
    var focusedWindowOnly = false
    var includeStyles = false
    var maxStringLength = 200

    var summary: [String: String] {
        [
            "maxDepth": "\(maxDepth)",
            "maxElements": "\(maxElements)",
            "visibleOnly": "\(visibleOnly)",
            "values": "\(includeValues)",
            "actions": "\(includeActions)",
            "menuBar": "\(includeMenuBar)",
            "focusedWindowOnly": "\(focusedWindowOnly)",
            "styles": "\(includeStyles)",
        ]
    }
}

struct EnableOptions {
    var electron = false      // AXManualAccessibility
    var enhancedUI = false    // AXEnhancedUserInterface
    var settle: Double = 1
}

// MARK: - Tree walker

final class TreeWalker {
    let ax: AXClient
    let opts: DumpOptions

    var elementCount = 0
    var maxDepthSeen = 0
    var roleCounts: [String: Int] = [:]
    var needsPixelsCount = 0
    var needsPixelsArea: Double = 0
    var styledCount = 0
    var styleKeys = Set<String>()
    var styleNanos: UInt64 = 0
    /// Elements already walked in this tree. Some apps report trees with cycles (a descendant
    /// listing an ancestor as a child), which would otherwise recurse to --max-depth and
    /// --max-elements on every branch.
    var seen = ElementSet([])
    var repeatedCount = 0

    static let attributes = [
        Attr.role, Attr.subrole, Attr.title, Attr.description, Attr.help, Attr.value,
        Attr.identifier, Attr.placeholder, Attr.position, Attr.size,
        Attr.enabled, Attr.focused, Attr.selected, Attr.children,
    ]

    /// Containers that carry no meaning of their own; a large childless one is probably custom-drawn content.
    static let opaqueLeafRoles: Set<String> = [
        "AXGroup", "AXImage", "AXUnknown", "AXLayoutArea", "AXLayoutItem",
        "AXScrollArea", "AXSplitGroup", "AXWebArea",
    ]

    static let textRoles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea", "AXComboBox"]

    init(ax: AXClient, opts: DumpOptions) {
        self.ax = ax
        self.opts = opts
    }

    func walk(_ element: AXUIElement, depth: Int) -> AXNode {
        seen.insert(element)
        elementCount += 1
        maxDepthSeen = max(maxDepthSeen, depth)

        let a = ax.attributes(element, Self.attributes)
        let role = (a[Attr.role] as? String) ?? "AXUnknown"
        let subrole = a[Attr.subrole] as? String
        roleCounts[role, default: 0] += 1

        var node = AXNode(role: role)
        let maxLen = opts.maxStringLength
        node.subrole = subrole
        node.title = cleanString(a[Attr.title], max: maxLen)
        node.label = cleanString(a[Attr.description], max: maxLen)
        node.help = cleanString(a[Attr.help], max: maxLen)
        node.identifier = cleanString(a[Attr.identifier], max: maxLen)
        node.placeholder = cleanString(a[Attr.placeholder], max: maxLen)

        let isSecure = subrole == "AXSecureTextField" || role == "AXSecureTextField"
        if isSecure {
            node.value = "<redacted>"
        } else if opts.includeValues, let value = a[Attr.value] {
            node.value = describeValue(value, max: maxLen)
        }

        var area: Double = 0
        if let origin = axPoint(a[Attr.position]), let size = axSize(a[Attr.size]) {
            node.frame = [origin.x, origin.y, size.width, size.height].map { round1(Double($0)) }
            area = Double(size.width * size.height)
        }
        if axBool(a[Attr.enabled]) == false { node.disabled = true }
        if axBool(a[Attr.focused]) == true { node.focused = true }
        if axBool(a[Attr.selected]) == true { node.selected = true }

        if opts.includeStyles, !isSecure, Self.textRoles.contains(role) {
            let start = DispatchTime.now()
            if let style = readStyle(element) {
                node.style = style
                styledCount += 1
                styleKeys.insert(style.key)
            }
            styleNanos &+= DispatchTime.now().uptimeNanoseconds &- start.uptimeNanoseconds
        }

        if opts.includeActions {
            let actions = ax.actionNames(element)
            if !actions.isEmpty { node.actions = actions }
        }

        let allChildren = asElements(a[Attr.children]) ?? []
        node.childCount = allChildren.count
        var children = allChildren

        if opts.visibleOnly && children.count > 20 {
            children = visibleSubset(of: element, role: role, children: children)
        }
        var omitted = allChildren.count - children.count

        var kids: [AXNode] = []
        var repeated = 0
        if depth >= opts.maxDepth {
            omitted += children.count
        } else {
            for child in children {
                if seen.contains(child) {
                    repeated += 1
                    continue
                }
                if elementCount >= opts.maxElements {
                    omitted += 1
                    continue
                }
                kids.append(walk(child, depth: depth + 1))
            }
        }
        if !kids.isEmpty { node.children = kids }
        if omitted > 0 { node.omittedChildren = omitted }
        if repeated > 0 {
            node.repeatedChildren = repeated
            repeatedCount += repeated
        }

        if allChildren.isEmpty, area >= 64 * 64, Self.opaqueLeafRoles.contains(role) {
            node.needsPixels = true
            needsPixelsCount += 1
            needsPixelsArea += area
        }
        return node
    }

    /// Text styling via AXAttributedStringForRange: style at the first character, plus the run count
    /// over the first 500 characters.
    private func readStyle(_ element: AXUIElement) -> TextStyle? {
        let count = (ax.attribute(element, "AXNumberOfCharacters") as? NSNumber)?.intValue ?? 0
        guard count > 0 else { return nil }
        var range = CFRange(location: 0, length: min(count, 500))
        guard let parameter = AXValueCreate(.cfRange, &range),
              let value = ax.parameterized(element, "AXAttributedStringForRange", parameter),
              let attributed = value as? NSAttributedString,
              attributed.length > 0 else { return nil }

        let attrs = attributed.attributes(at: 0, effectiveRange: nil)
        var style = TextStyle()
        if let font = attrs[NSAttributedString.Key("AXFont")] as? [String: Any] {
            style.font = font["AXFontName"] as? String
            style.family = font["AXFontFamily"] as? String
            style.size = (font["AXFontSize"] as? NSNumber).map { round1($0.doubleValue) }
        }
        if let fg = attrs[NSAttributedString.Key("AXForegroundColor")] {
            style.color = hexColor(fg as AnyObject)
        }
        if let bg = attrs[NSAttributedString.Key("AXBackgroundColor")] {
            style.background = hexColor(bg as AnyObject)
        }
        var runs = 0
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { _, _, _ in
            runs += 1
        }
        style.runs = runs
        return style
    }

    /// For big lists and tables, keep only what's on screen (plus non-row children such as headers).
    private func visibleSubset(of element: AXUIElement, role: String, children: [AXUIElement]) -> [AXUIElement] {
        if role == "AXTable" || role == "AXOutline",
           let visibleRows = asElements(ax.attribute(element, Attr.visibleRows)),
           let rows = asElements(ax.attribute(element, Attr.rows)) {
            let visible = ElementSet(visibleRows)
            let allRows = ElementSet(rows)
            return children.filter { !allRows.contains($0) || visible.contains($0) }
        }
        if let visible = asElements(ax.attribute(element, Attr.visibleChildren)),
           !visible.isEmpty, visible.count < children.count {
            return visible
        }
        return children
    }
}

// MARK: - Dumping

func dumpTree(_ root: AXUIElement, client: AXClient, opts: DumpOptions) -> (WindowDump, TreeWalker) {
    let walker = TreeWalker(ax: client, opts: opts)
    let start = DispatchTime.now()
    let tree = walker.walk(root, depth: 0)
    let readMs = ms(since: start)

    var ratio: Double? = nil
    if let frame = tree.frame, frame.count == 4, frame[2] * frame[3] > 0 {
        ratio = round3(min(1, walker.needsPixelsArea / (frame[2] * frame[3])))
    }
    let dump = WindowDump(
        title: tree.title,
        frame: tree.frame,
        elements: walker.elementCount,
        maxDepth: walker.maxDepthSeen,
        readMs: round1(readMs),
        needsPixelsRegions: walker.needsPixelsCount,
        needsPixelsAreaRatio: ratio,
        styledElements: opts.includeStyles ? walker.styledCount : nil,
        uniqueStyles: opts.includeStyles ? walker.styleKeys.count : nil,
        styleMs: opts.includeStyles ? round1(Double(walker.styleNanos) / 1_000_000) : nil,
        repeatedElements: walker.repeatedCount,
        tree: tree
    )
    return (dump, walker)
}

/// Sets the enablement flags on the app. Returns the AX result for each flag that was set.
func applyEnableFlags(_ app: NSRunningApplication, _ enable: EnableOptions) -> [String: String]? {
    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    var results: [String: String] = [:]
    if enable.electron {
        // Some Electron versions report a failure here even when it works; check the element count instead.
        let err = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        results["AXManualAccessibility"] = axErrorName(err)
    }
    if enable.enhancedUI {
        let err = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        results["AXEnhancedUserInterface"] = axErrorName(err)
    }
    if results.isEmpty { return nil }
    if enable.settle > 0 { spin(enable.settle) }
    return results
}

/// AXEnhancedUserInterface can disturb window animations and window managers, so turn it back off.
func resetEnhancedUI(_ app: NSRunningApplication) {
    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
}

func dumpApp(_ app: NSRunningApplication, opts: DumpOptions, enableFlags: [String: String]?) -> AppDump {
    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    let client = AXClient()
    let start = DispatchTime.now()

    var windowElements: [AXUIElement] = []
    if opts.focusedWindowOnly {
        if let window = asElement(client.attribute(appElement, Attr.focusedWindow)) {
            windowElements = [window]
        }
    } else {
        windowElements = asElements(client.attribute(appElement, Attr.windows)) ?? []
    }

    var windows: [WindowDump] = []
    var roleCounts: [String: Int] = [:]
    var needsPixels = 0
    var elements = 0
    var styled = 0
    var styleKeys = Set<String>()
    var styleNanos: UInt64 = 0
    var repeated = 0

    func absorb(_ walker: TreeWalker) {
        elements += walker.elementCount
        needsPixels += walker.needsPixelsCount
        styled += walker.styledCount
        styleKeys.formUnion(walker.styleKeys)
        styleNanos &+= walker.styleNanos
        repeated += walker.repeatedCount
        for (role, count) in walker.roleCounts { roleCounts[role, default: 0] += count }
    }

    for window in windowElements {
        let (dump, walker) = dumpTree(window, client: client, opts: opts)
        windows.append(dump)
        absorb(walker)
    }

    var menuBar: WindowDump? = nil
    if opts.includeMenuBar, let bar = asElement(client.attribute(appElement, Attr.menuBar)) {
        let (dump, walker) = dumpTree(bar, client: client, opts: opts)
        menuBar = dump
        absorb(walker)
    }

    let totals = Totals(
        elements: elements,
        readMs: round1(ms(since: start)),
        axCalls: client.calls,
        axTimeMs: round1(client.timeMs),
        axErrors: client.errors,
        axTimeouts: client.timeouts,
        needsPixelsRegions: needsPixels,
        styledElements: opts.includeStyles ? styled : nil,
        uniqueStyles: opts.includeStyles ? styleKeys.count : nil,
        styleMs: opts.includeStyles ? round1(Double(styleNanos) / 1_000_000) : nil,
        repeatedElements: repeated,
        roleCounts: roleCounts
    )

    return AppDump(
        app: app.localizedName ?? "pid \(app.processIdentifier)",
        bundleId: app.bundleIdentifier,
        pid: app.processIdentifier,
        capturedAt: ISO8601DateFormatter().string(from: Date()),
        options: opts.summary,
        enableFlags: enableFlags,
        totals: totals,
        windows: windows,
        menuBar: menuBar
    )
}

func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
    return try encoder.encode(value)
}

func summaryLine(_ dump: AppDump) -> String {
    let t = dump.totals
    let maxDepth = dump.windows.map(\.maxDepth).max() ?? 0
    return "\(dump.app): \(dump.windows.count) window(s), \(t.elements) elements, depth \(maxDepth), "
        + "read \(t.readMs) ms (\(t.axCalls) AX calls, \(t.axErrors) errors, \(t.axTimeouts) timeouts), "
        + "\(t.needsPixelsRegions) region(s) needing pixels, \(t.repeatedElements) repeated element(s) skipped"
        + (t.styledElements.map { ", \($0) styled text elements (\(t.uniqueStyles ?? 0) unique styles, \(t.styleMs ?? 0) ms)" } ?? "")
}
