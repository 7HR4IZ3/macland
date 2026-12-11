// Text styles (D15, D19): read from AX attributed strings, normalized to protocol `Style`s and interned
// in one host-wide table, so a style has the same small ID in every window and session. Sessions send
// each table entry to a client once per window (MLServer), before the first node that uses it.
//
// Colours are packed 0xRRGGBBAA in sRGB (node.proto `fixed32 ... RGBA`).

import AppKit
import ApplicationServices
import CoreText
import Foundation
import MLProtocol

/// A normalized text style, before it gets a table ID.
public struct TextStyle: Hashable, Sendable {
    public var family: String
    public var generic: MLGeneric
    public var size: Float          // points, rounded to 0.5
    public var weight: UInt32       // 100–900
    public var italic = false
    public var fg: UInt32           // RGBA
    public var bg: UInt32 = 0       // RGBA, 0 = none
    public var deco: UInt32 = 0     // Decoration bits
}

/// The host's font and style tables. Thread-safe: readers on app queues intern, sessions look up.
public final class TextStyleTable: @unchecked Sendable {
    public static let shared = TextStyleTable()

    private let lock = NSLock()
    private var styleIDs: [TextStyle: UInt32] = [:]
    private var styles: [UInt32: MLStyle] = [:]
    private var fontIDs: [String: UInt32] = [:]
    private var fonts: [UInt32: MLFont] = [:]

    public init() {}

    /// The style's table ID (1-based; 0 means "no style": the client's default for the kind).
    public func intern(_ s: TextStyle) -> UInt32 {
        lock.lock(); defer { lock.unlock() }
        if let id = styleIDs[s] { return id }
        let fontKey = "\(s.generic.rawValue)|\(s.family)"
        let fontID: UInt32
        if let f = fontIDs[fontKey] { fontID = f } else {
            fontID = UInt32(fontIDs.count + 1)
            fontIDs[fontKey] = fontID
            var f = MLFont(); f.id = fontID; f.family = s.family; f.generic = s.generic
            fonts[fontID] = f
        }
        let id = UInt32(styleIDs.count + 1)
        styleIDs[s] = id
        var m = MLStyle()
        m.id = id; m.font = fontID; m.size = s.size; m.weight = s.weight; m.italic = s.italic
        m.fg = s.fg; m.bg = s.bg; m.deco = s.deco
        styles[id] = m
        return id
    }

    public func style(_ id: UInt32) -> MLStyle? { lock.lock(); defer { lock.unlock() }; return styles[id] }
    public func font(_ id: UInt32) -> MLFont? { lock.lock(); defer { lock.unlock() }; return fonts[id] }
    public var count: Int { lock.lock(); defer { lock.unlock() }; return styles.count }
}

/// What a text element's style read produced: the node's style and, for mixed text, its runs.
public struct StyledText: Equatable, Sendable {
    public var style: UInt32
    public var runs: [Run]
    public struct Run: Equatable, Sendable {
        public var len: UInt32       // UTF-16 code units
        public var style: UInt32
        public init(len: UInt32, style: UInt32) { self.len = len; self.style = style }
    }
}

/// Per-window cache (D19): an element's style is read again only when its text changes. Used only on the
/// app's queue, by one read at a time.
public final class StyleCache: @unchecked Sendable {
    var entries: [ElementRef: (text: String, styled: StyledText?)] = [:]
    var touched = Set<ElementRef>()
    public private(set) var hits = 0, misses = 0
    public init() {}

    func lookup(_ ref: ElementRef, text: String) -> StyledText?? {
        touched.insert(ref)
        guard let e = entries[ref], e.text == text else { misses += 1; return nil }
        hits += 1
        return .some(e.styled)
    }
    func store(_ ref: ElementRef, text: String, _ s: StyledText?) { entries[ref] = (text, s) }

    /// Drops elements the last read didn't see.
    func endRead() {
        entries = entries.filter { touched.contains($0.key) }
        touched.removeAll(keepingCapacity: true)
    }
}

enum StyleReader {
    /// Longest text range whose runs are read; the rest of the text takes the node's style.
    static let maxRange = 2000

    static let fontKey = NSAttributedString.Key("AXFont")
    static let fgKey = NSAttributedString.Key("AXForegroundColor")
    static let bgKey = NSAttributedString.Key("AXBackgroundColor")
    static let underlineKey = NSAttributedString.Key("AXUnderline")
    static let strikeKey = NSAttributedString.Key("AXStrikethrough")

    /// Normalizes an attributed string from AX into a node style plus runs (runs only when mixed).
    static func styled(_ a: NSAttributedString, table: TextStyleTable, defaultFG: UInt32) -> StyledText? {
        guard a.length > 0 else { return nil }
        var runs: [StyledText.Run] = []
        var cache: [NSDictionary: UInt32] = [:]
        a.enumerateAttributes(in: NSRange(location: 0, length: a.length), options: []) { attrs, range, _ in
            let key = attrs as NSDictionary
            let id: UInt32
            if let c = cache[key] { id = c } else {
                id = style(attrs, defaultFG: defaultFG).map(table.intern) ?? 0
                cache[key] = id
            }
            if let last = runs.last, last.style == id { runs[runs.count - 1].len += UInt32(range.length) }
            else { runs.append(.init(len: UInt32(range.length), style: id)) }
        }
        guard let first = runs.first, first.style != 0 || runs.count > 1 else { return nil }
        return StyledText(style: first.style, runs: runs.count > 1 ? runs : [])
    }

    static func style(_ attrs: [NSAttributedString.Key: Any], defaultFG: UInt32) -> TextStyle? {
        guard let f = attrs[fontKey] as? [String: Any], let size = (f["AXFontSize"] as? NSNumber)?.doubleValue else { return nil }
        let name = f["AXFontName"] as? String ?? ""
        let family = f["AXFontFamily"] as? String ?? ""
        let (fam, generic, weight, italic) = describe(name: name, family: family, size: size)
        var s = TextStyle(family: fam, generic: generic, size: Float((size * 2).rounded() / 2), weight: weight, italic: italic, fg: defaultFG)
        if let c = attrs[fgKey], let rgba = rgba(c as AnyObject) { s.fg = rgba }
        if let c = attrs[bgKey], let rgba = rgba(c as AnyObject), rgba & 0xFF != 0 { s.bg = rgba }
        if (attrs[underlineKey] as? NSNumber)?.intValue ?? 0 != 0 { s.deco |= UInt32(MLDecoration.underline.rawValue) }
        if (attrs[strikeKey] as? NSNumber)?.intValue ?? 0 != 0 { s.deco |= UInt32(MLDecoration.strikethrough.rawValue) }
        return s
    }

    private static let describeLock = NSLock()
    nonisolated(unsafe) private static var described: [String: (String, MLGeneric, UInt32, Bool)] = [:]

    /// Family, generic class, weight and italic from the font's own traits (CoreText knows the system
    /// font's private names, e.g. ".SFNS-Semibold").
    static func describe(name: String, family: String, size: Double) -> (String, MLGeneric, UInt32, Bool) {
        let key = name + "|" + family
        describeLock.lock()
        if let d = described[key] { describeLock.unlock(); return d }
        describeLock.unlock()

        // The system font's private names (".SFNS-Semibold") don't resolve by name (CoreText falls back to
        // Times), so its weight and slant come from the name's style suffix.
        if name.hasPrefix(".") || family.hasPrefix(".") {
            let styleName = (name.split(separator: "-").last.map(String.init) ?? "").lowercased()
            let rounded = name.lowercased().contains("rounded")
            let d = (rounded ? "SF Pro Rounded" : "SF Pro", rounded ? MLGeneric.rounded : .system,
                     weight(named: styleName), styleName.contains("italic"))
            describeLock.lock(); described[key] = d; describeLock.unlock()
            return d
        }
        let font = CTFontCreateWithName((name.isEmpty ? family : name) as CFString, CGFloat(size), nil)
        let traits = CTFontCopyTraits(font) as NSDictionary
        let w = (traits[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
        let sym = CTFontSymbolicTraits(rawValue: (traits[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value ?? 0)
        let fam = family.isEmpty ? CTFontCopyFamilyName(font) as String : family
        let lower = (fam + " " + name).lowercased()

        let generic: MLGeneric
        var outFamily = fam
        if lower.contains("sf pro rounded") || lower.contains("sfrounded") {
            generic = .rounded; outFamily = "SF Pro Rounded"
        } else if lower.contains("sf pro") || lower.contains("system font") {
            generic = .system; outFamily = "SF Pro"
        } else if sym.contains(.traitMonoSpace) || lower.contains("mono") || lower.contains("menlo") || lower.contains("courier") {
            generic = .mono
        } else {
            // Serif style classes (CTFontStylisticClass in the top four bits): old style … slab, freeform.
            let cls = (sym.rawValue & CTFontSymbolicTraits.traitClassMask.rawValue) >> 28
            generic = [1, 2, 3, 4, 5, 7].contains(cls) ? .serif : .sans
        }
        let d = (outFamily, generic, weight(w), sym.contains(.traitItalic))
        describeLock.lock(); described[key] = d; describeLock.unlock()
        return d
    }

    static func weight(named n: String) -> UInt32 {
        let table: [(String, UInt32)] = [("ultralight", 100), ("thin", 200), ("light", 300), ("medium", 500),
                                         ("semibold", 600), ("bold", 700), ("heavy", 800), ("black", 900)]
        return table.first { n.contains($0.0) }?.1 ?? 400
    }

    /// CoreText weight (−1…1) to CSS weight: the nearest of NSFont.Weight's named steps.
    static func weight(_ w: Double) -> UInt32 {
        let steps: [(Double, UInt32)] = [(-0.8, 100), (-0.6, 200), (-0.4, 300), (0, 400), (0.23, 500), (0.3, 600), (0.4, 700), (0.56, 800), (0.62, 900)]
        return steps.min { abs($0.0 - w) < abs($1.0 - w) }!.1
    }

    /// A CGColor (or NSColor) as sRGB 0xRRGGBBAA.
    static func rgba(_ v: AnyObject) -> UInt32? {
        var cg: CGColor?
        if CFGetTypeID(v) == CGColor.typeID { cg = (v as! CGColor) }
        else if let ns = v as? NSColor { cg = ns.cgColor }
        guard let c = cg?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let comps = c.components else { return nil }
        let rgb: [CGFloat] = comps.count >= 3 ? Array(comps.prefix(3)) : [comps[0], comps[0], comps[0]]
        let a = comps.last ?? 1
        func b(_ x: CGFloat) -> UInt32 { UInt32((min(max(x, 0), 1) * 255).rounded()) }
        let r: UInt32 = b(rgb[0]) << 24, g: UInt32 = b(rgb[1]) << 16, bl: UInt32 = b(rgb[2]) << 8
        return r | g | bl | b(a)
    }

    /// The label colour of the current appearance, for text that has no colour attribute.
    static func defaultForeground() -> UInt32 {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? 0xFFFF_FFD8 : 0x0000_00D8
    }
}
