import AppKit
import ApplicationServices
import Foundation

// MARK: - Attribute names (string literals, so there's no doubt how the SDK constants import)

enum Attr {
    static let role = "AXRole"
    static let subrole = "AXSubrole"
    static let title = "AXTitle"
    static let description = "AXDescription"
    static let help = "AXHelp"
    static let value = "AXValue"
    static let identifier = "AXIdentifier"
    static let placeholder = "AXPlaceholderValue"
    static let position = "AXPosition"
    static let size = "AXSize"
    static let enabled = "AXEnabled"
    static let focused = "AXFocused"
    static let selected = "AXSelected"
    static let children = "AXChildren"
    static let windows = "AXWindows"
    static let focusedWindow = "AXFocusedWindow"
    static let menuBar = "AXMenuBar"
    static let rows = "AXRows"
    static let visibleRows = "AXVisibleRows"
    static let visibleChildren = "AXVisibleChildren"
    static let focusedApplication = "AXFocusedApplication"
}

// MARK: - Instrumented AX client

/// Wraps AX calls so every call is counted and timed.
final class AXClient {
    var calls = 0
    var errors = 0
    var timeouts = 0
    var nanos: UInt64 = 0

    var timeMs: Double { Double(nanos) / 1_000_000 }

    private func timed<T>(_ body: () -> T) -> T {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let result = body()
        nanos &+= DispatchTime.now().uptimeNanoseconds &- t0
        calls += 1
        return result
    }

    private func track(_ err: AXError) {
        switch err {
        case .success, .noValue, .attributeUnsupported, .parameterizedAttributeUnsupported:
            break
        case .cannotComplete:
            timeouts += 1
            errors += 1
        default:
            errors += 1
        }
    }

    func attribute(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let err = timed { AXUIElementCopyAttributeValue(el, name as CFString, &value) }
        track(err)
        return err == .success ? value : nil
    }

    /// One round trip for many attributes. Missing attributes are simply absent from the result.
    func attributes(_ el: AXUIElement, _ names: [String]) -> [String: CFTypeRef] {
        var array: CFArray?
        let err = timed { AXUIElementCopyMultipleAttributeValues(el, names as CFArray, [], &array) }
        track(err)
        var out: [String: CFTypeRef] = [:]
        guard err == .success, let values = array as? [AnyObject] else { return out }
        for (index, value) in values.enumerated() where index < names.count {
            if isAXErrorValue(value) { continue }
            out[names[index]] = value
        }
        return out
    }

    func parameterized(_ el: AXUIElement, _ name: String, _ parameter: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        let err = timed { AXUIElementCopyParameterizedAttributeValue(el, name as CFString, parameter, &value) }
        track(err)
        return err == .success ? value : nil
    }

    func actionNames(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        let err = timed { AXUIElementCopyActionNames(el, &names) }
        track(err)
        guard err == .success else { return [] }
        return (names as? [String]) ?? []
    }
}

// MARK: - Value helpers

func isAXErrorValue(_ value: AnyObject) -> Bool {
    guard CFGetTypeID(value) == AXValueGetTypeID() else { return false }
    return AXValueGetType(value as! AXValue) == .axError
}

func asElement(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

func asElements(_ value: CFTypeRef?) -> [AXUIElement]? {
    guard let value else { return nil }
    return value as? [AXUIElement]
}

func axPoint(_ value: CFTypeRef?) -> CGPoint? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
}

func axSize(_ value: CFTypeRef?) -> CGSize? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var size = CGSize.zero
    return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
}

func axBool(_ value: CFTypeRef?) -> Bool? {
    (value as? NSNumber)?.boolValue
}

func cleanString(_ value: CFTypeRef?, max: Int) -> String? {
    guard let string = value as? String else { return nil }
    return clip(string, max: max)
}

func clip(_ string: String, max: Int) -> String? {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    return trimmed.count > max ? String(trimmed.prefix(max)) + "…" : trimmed
}

/// Human-readable summary of an AXValue attribute of any type.
func describeValue(_ value: CFTypeRef, max: Int) -> String? {
    if let string = value as? String { return clip(string, max: max) }
    if CFGetTypeID(value) == CFBooleanGetTypeID() { return (value as? NSNumber)?.boolValue == true ? "true" : "false" }
    if let number = value as? NSNumber { return number.stringValue }
    if let attributed = value as? NSAttributedString { return clip(attributed.string, max: max) }
    if CFGetTypeID(value) == AXValueGetTypeID() { return "<AXValue type \(AXValueGetType(value as! AXValue).rawValue)>" }
    if CFGetTypeID(value) == AXUIElementGetTypeID() { return "<element>" }
    if let array = value as? [AnyObject] { return "<array of \(array.count)>" }
    if let url = value as? URL { return clip(url.absoluteString, max: max) }
    return "<other>"
}

/// "#RRGGBBAA" in sRGB for a CGColor, or nil for anything else.
func hexColor(_ value: AnyObject) -> String? {
    guard CFGetTypeID(value) == CGColor.typeID else { return nil }
    let color = value as! CGColor
    let srgb = CGColorSpace(name: CGColorSpace.sRGB).flatMap {
        color.converted(to: $0, intent: .defaultIntent, options: nil)
    } ?? color
    guard let c = srgb.components, !c.isEmpty else { return nil }
    let rgb: [CGFloat] = c.count >= 3 ? [c[0], c[1], c[2]] : [c[0], c[0], c[0]]
    let bytes = (rgb + [srgb.alpha]).map { Int((max(0, min(1, $0)) * 255).rounded()) }
    return "#" + bytes.map { String(format: "%02X", $0) }.joined()
}

func axErrorName(_ err: AXError) -> String {
    switch err {
    case .success: return "success"
    case .failure: return "failure"
    case .illegalArgument: return "illegalArgument"
    case .invalidUIElement: return "invalidUIElement"
    case .invalidUIElementObserver: return "invalidUIElementObserver"
    case .cannotComplete: return "cannotComplete"
    case .attributeUnsupported: return "attributeUnsupported"
    case .actionUnsupported: return "actionUnsupported"
    case .notificationUnsupported: return "notificationUnsupported"
    case .notImplemented: return "notImplemented"
    case .notificationAlreadyRegistered: return "notificationAlreadyRegistered"
    case .notificationNotRegistered: return "notificationNotRegistered"
    case .apiDisabled: return "apiDisabled"
    case .noValue: return "noValue"
    case .parameterizedAttributeUnsupported: return "parameterizedAttributeUnsupported"
    case .notEnoughPrecision: return "notEnoughPrecision"
    @unknown default: return "error \(err.rawValue)"
    }
}

/// Set-like lookup for AXUIElements (CFHash buckets + CFEqual).
struct ElementSet {
    private var buckets: [CFHashCode: [AXUIElement]] = [:]

    init(_ elements: [AXUIElement]) {
        for element in elements {
            buckets[CFHash(element), default: []].append(element)
        }
    }

    func contains(_ element: AXUIElement) -> Bool {
        buckets[CFHash(element)]?.contains(where: { CFEqual($0, element) }) ?? false
    }

    /// Adds the element; returns false if it was already present.
    @discardableResult
    mutating func insert(_ element: AXUIElement) -> Bool {
        if contains(element) { return false }
        buckets[CFHash(element), default: []].append(element)
        return true
    }
}

// MARK: - Permissions, apps, timing

func isTrusted(prompt: Bool) -> Bool {
    let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
}

func regularApps() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
}

func findApp(_ query: String) -> NSRunningApplication? {
    let q = query.lowercased()
    let apps = regularApps()
    return apps.first { $0.localizedName?.lowercased() == q || $0.bundleIdentifier?.lowercased() == q }
        ?? apps.first { ($0.localizedName?.lowercased().contains(q) ?? false) }
}

/// Frontmost app via the system-wide AX element (reliable in a CLI with no run loop history).
func frontmostApp() -> NSRunningApplication? {
    let systemWide = AXUIElementCreateSystemWide()
    var ref: CFTypeRef?
    if AXUIElementCopyAttributeValue(systemWide, Attr.focusedApplication as CFString, &ref) == .success,
       let appElement = asElement(ref) {
        var pid: pid_t = 0
        if AXUIElementGetPid(appElement, &pid) == .success {
            return NSRunningApplication(processIdentifier: pid)
        }
    }
    return NSWorkspace.shared.frontmostApplication
}

func spin(_ seconds: Double) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
}

func ms(since start: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds &- start.uptimeNanoseconds) / 1_000_000
}

func round1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

func eprint(_ message: String) {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
}
