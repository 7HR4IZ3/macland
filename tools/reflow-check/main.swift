// Spike S5: do Mac apps reflow well when the host resizes their window to the panel budget (D38)?
//
//   swiftc -O tools/reflow-check/main.swift -o /tmp/reflow-check
//   /tmp/reflow-check --out ax-dumps/s5 Finder Notes Safari "System Settings" Slack Xcode
//
// For each app: activate it, take its focused window, resize it (via AXSize) to each width in
// --widths, wait for the AX tree to settle, measure, screenshot, then restore the original frame.
// Needs Accessibility permission; screenshots also need Screen Recording permission.
// Output (screenshots, results.md) contains window content: keep it out of git (ax-dumps/ is ignored).

import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)

var widths: [Double] = [800, 600, 480]
var outDir = "ax-dumps/s5"
var appNames: [String] = []
var args = CommandLine.arguments.dropFirst().makeIterator()
while let arg = args.next() {
    switch arg {
    case "--widths": widths = (args.next() ?? "").split(separator: ",").compactMap { Double($0) }
    case "--out": outDir = args.next() ?? outDir
    default: appNames.append(arg)
    }
}
guard AXIsProcessTrusted() else { print("Accessibility permission is required."); exit(1) }
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

// MARK: - AX helpers

func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}

func batch(_ e: AXUIElement, _ names: [String]) -> [String: Any] {
    var values: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(e, names as CFArray, [], &values) == .success,
          let array = values as? [Any] else { return [:] }
    var out: [String: Any] = [:]
    for (name, value) in zip(names, array) where CFGetTypeID(value as CFTypeRef) != AXValueGetTypeID() || AXValueGetType(value as! AXValue) != .axError {
        out[name] = value
    }
    return out
}

func point(_ v: Any?) -> CGPoint? {
    guard let v, CFGetTypeID(v as CFTypeRef) == AXValueGetTypeID() else { return nil }
    var p = CGPoint.zero
    return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
}

func size(_ v: Any?) -> CGSize? {
    guard let v, CFGetTypeID(v as CFTypeRef) == AXValueGetTypeID() else { return nil }
    var s = CGSize.zero
    return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
}

func frame(_ e: AXUIElement) -> CGRect? {
    guard let p = point(attr(e, "AXPosition")), let s = size(attr(e, "AXSize")) else { return nil }
    return CGRect(origin: p, size: s)
}

@discardableResult
func setFrame(_ e: AXUIElement, _ r: CGRect) -> (AXError, AXError) {
    var p = r.origin, s = r.size
    let pe = AXUIElementSetAttributeValue(e, "AXPosition" as CFString, AXValueCreate(.cgPoint, &p)!)
    let se = AXUIElementSetAttributeValue(e, "AXSize" as CFString, AXValueCreate(.cgSize, &s)!)
    return (pe, se)
}

// MARK: - Measuring a window

let textRoles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea", "AXLink", "AXHeading"]
let controlRoles: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
                                 "AXTextField", "AXSearchField", "AXComboBox", "AXSlider", "AXLink", "AXTab"]
let clipRoles: Set<String> = ["AXScrollArea", "AXWebArea"]   // content inside these may legitimately extend past the edge

struct Measure {
    var elements = 0
    var visibleText = 0, visibleControls = 0
    var cutText = 0, cutControls = 0          // partly past the window's right edge, outside any scroll area
    var hiddenText = 0, hiddenControls = 0    // entirely past the right edge, outside any scroll area
    var overflowButtons = 0                    // toolbar ">>" overflow menus
    var textSignature = 0                      // hash of all text, to detect settle
}

func measure(_ window: AXUIElement, bounds: CGRect) -> Measure {
    var m = Measure()
    var seen = Set<Int>()
    func walk(_ e: AXUIElement, depth: Int, inScroll: Bool) {
        let h = Int(CFHash(e))
        if seen.contains(h) || depth > 40 || m.elements > 20_000 { return }
        seen.insert(h)
        m.elements += 1
        let a = batch(e, ["AXRole", "AXPosition", "AXSize", "AXValue", "AXTitle", "AXDescription", "AXChildren", "AXSubrole"])
        let role = a["AXRole"] as? String ?? ""
        let text = [a["AXValue"] as? String, a["AXTitle"] as? String, a["AXDescription"] as? String].compactMap { $0 }.joined()
        m.textSignature = m.textSignature &* 31 &+ text.hashValue
        if role == "AXButton", (a["AXDescription"] as? String)?.lowercased().contains("overflow") == true
            || (a["AXSubrole"] as? String) == "AXToolbarOverflowButton" { m.overflowButtons += 1 }
        if let p = point(a["AXPosition"]), let s = size(a["AXSize"]), s.width > 1, s.height > 1, !inScroll {
            let r = CGRect(origin: p, size: s)
            let isText = textRoles.contains(role) && !text.isEmpty
            let isControl = controlRoles.contains(role)
            if isText || isControl {
                let fullyOut = r.minX >= bounds.maxX - 1
                let partlyOut = !fullyOut && r.maxX > bounds.maxX + 2
                if isText { m.visibleText += fullyOut ? 0 : 1; m.cutText += partlyOut ? 1 : 0; m.hiddenText += fullyOut ? 1 : 0 }
                if isControl { m.visibleControls += fullyOut ? 0 : 1; m.cutControls += partlyOut ? 1 : 0; m.hiddenControls += fullyOut ? 1 : 0 }
            }
        }
        let nowInScroll = inScroll || clipRoles.contains(role)
        for child in (a["AXChildren"] as? [AXUIElement]) ?? [] { walk(child, depth: depth + 1, inScroll: nowInScroll) }
    }
    walk(window, depth: 0, inScroll: false)
    return m
}

/// Re-measures until two reads in a row match (or 3 s pass); returns the measure and settle time.
func settle(_ window: AXUIElement, bounds: () -> CGRect) -> (Measure, Int) {
    let start = Date()
    var last = measure(window, bounds: bounds())
    while Date().timeIntervalSince(start) < 3 {
        usleep(150_000)
        let next = measure(window, bounds: bounds())
        if next.textSignature == last.textSignature && next.elements == last.elements {
            return (next, Int(Date().timeIntervalSince(start) * 1000))
        }
        last = next
    }
    return (last, 3000)
}

// MARK: - Screenshots

func windowID(pid: pid_t, frame: CGRect) -> CGWindowID? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let candidates = list.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    func distance(_ w: [String: Any]) -> Double {
        guard let b = w[kCGWindowBounds as String] as? [String: Double] else { return .infinity }
        return abs((b["X"] ?? 0) - frame.minX) + abs((b["Y"] ?? 0) - frame.minY) + abs((b["Width"] ?? 0) - frame.width)
    }
    return candidates.min { distance($0) < distance($1) }.flatMap { $0[kCGWindowNumber as String] as? CGWindowID }
}

func screenshot(pid: pid_t, frame: CGRect, to path: String) {
    guard let id = windowID(pid: pid, frame: frame) else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l\(id)", path]
    try? p.run()
    p.waitUntilExit()
}

// MARK: - Run

func slug(_ s: String) -> String { s.replacingOccurrences(of: " ", with: "-") }

var report = ["# S5 reflow check", "",
              "- Captured: \(ISO8601DateFormatter().string(from: Date()))",
              "- Widths: \(widths.map { "\(Int($0))" }.joined(separator: ", ")) pt; height kept. \"Cut\" = partly past the right edge, \"hidden\" = entirely past it (outside scroll and web areas).", "",
              "| App | Width asked → got | Elements | Text visible / cut / hidden | Controls visible / cut / hidden | Overflow menus | Settle (ms) | Resize call |",
              "| --- | --- | ---: | --- | --- | ---: | ---: | --- |"]

for name in appNames {
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else {
        print("\(name): not running"); continue
    }
    app.activate()
    usleep(1_200_000)
    let appEl = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(appEl, 1.0)
    guard let window = (attr(appEl, "AXFocusedWindow") ?? attr(appEl, "AXMainWindow")).map({ $0 as! AXUIElement }),
          let original = frame(window) else {
        print("\(name): no focused window on this Space"); continue
    }
    print("\(name): original \(Int(original.width))×\(Int(original.height))")
    let (m0, _) = settle(window) { frame(window) ?? original }
    func row(_ label: String, _ m: Measure, _ settleMs: Int, _ call: String) {
        report.append("| \(name) | \(label) | \(m.elements) | \(m.visibleText) / \(m.cutText) / \(m.hiddenText) | \(m.visibleControls) / \(m.cutControls) / \(m.hiddenControls) | \(m.overflowButtons) | \(settleMs) | \(call) |")
    }
    row("original \(Int(original.width))", m0, 0, "")
    screenshot(pid: app.processIdentifier, frame: original, to: "\(outDir)/\(slug(name))-orig.png")

    for w in widths {
        let target = CGRect(x: original.minX, y: original.minY, width: w, height: original.height)
        let t0 = Date()
        let (_, se) = setFrame(window, target)
        let callMs = Int(Date().timeIntervalSince(t0) * 1000)
        let (m, settleMs) = settle(window) { frame(window) ?? target }
        let got = frame(window) ?? target
        row("\(Int(w)) → \(Int(got.width))", m, settleMs, se == .success ? "ok, \(callMs) ms" : "error \(se.rawValue)")
        screenshot(pid: app.processIdentifier, frame: got, to: "\(outDir)/\(slug(name))-\(Int(w)).png")
        print("  \(Int(w)) → \(Int(got.width)): text cut \(m.cutText)/hidden \(m.hiddenText), controls cut \(m.cutControls)/hidden \(m.hiddenControls), settle \(settleMs) ms")
    }

    setFrame(window, original)
    usleep(300_000)
    let restored = frame(window)
    let ok = restored.map { abs($0.width - original.width) < 2 && abs($0.minX - original.minX) < 2 } ?? false
    print("  restored: \(ok ? "yes" : "NO, now \(restored.map { "\($0)" } ?? "?")")")
    if !ok { setFrame(window, original) }
}

try? report.joined(separator: "\n").appending("\n").write(toFile: "\(outDir)/results.md", atomically: true, encoding: .utf8)
print("Wrote \(outDir)/results.md and screenshots")
