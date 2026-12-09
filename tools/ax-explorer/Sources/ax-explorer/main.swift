import AppKit
import ApplicationServices
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
ax-explorer: inspect what macOS apps expose through the Accessibility API.

USAGE
  ax-explorer list
  ax-explorer dump  [target] [dump options] [--out FILE]
  ax-explorer bench [--apps "Finder,Notes,..."] [--out-dir DIR] [--repeat N] [dump options]
  ax-explorer watch [target] [--seconds N] [--quiet]

TARGET (dump, watch)
  --app NAME          app name or bundle id (e.g. Finder, com.apple.Notes)
  --pid PID
  --delay SECONDS     with no --app/--pid, wait, then use the frontmost app
                      (switch to the app you want during the delay)

DUMP OPTIONS
  --focused-window    only the focused window (default: all windows)
  --menubar           also dump the app's menu bar
  --visible-only      only on-screen rows/children for large lists and tables
  --max-depth N       default 64
  --max-elements N    default 20000
  --no-values         don't record element values
  --no-actions        don't record action names (fewer AX calls)
  --styles            read text styles (font, size, colours) of text elements
  --timeout SECONDS   AX messaging timeout per call (default 2)
  --electron          set AXManualAccessibility first (exposes Electron trees)
  --no-electron       bench only: don't set AXManualAccessibility
  --enhanced-ui       set AXEnhancedUserInterface first (Chromium); reset after
  --settle SECONDS    wait after setting flags (default 1)

OTHER
  --no-prompt         don't show the Accessibility permission prompt
  -h, --help

Run from Terminal (or iTerm, VS Code): that app needs Accessibility permission in
System Settings > Privacy & Security > Accessibility.
"""

let defaultBenchApps = ["Finder", "Notes", "Mail", "Safari", "System Settings", "Google Chrome", "Slack", "Code"]

// MARK: - Argument parsing

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first, !["-h", "--help", "help"].contains(command) else {
    print(usage)
    exit(arguments.isEmpty ? 1 : 0)
}
arguments.removeFirst()

var opts = DumpOptions()
var enable = EnableOptions()
var benchElectron = true
var appQuery: String?
var pidArg: pid_t?
var delay = 0.0
var outFile: String?
var outDir = "ax-dumps"
var benchApps = defaultBenchApps
var repeatCount = 3
var timeout: Float = 2
var watchSeconds = 30.0
var quiet = false
var prompt = true

func fail(_ message: String) -> Never {
    eprint("error: \(message)\n\nRun `ax-explorer --help` for usage.")
    exit(1)
}

var argIndex = 0
func nextValue(_ flag: String) -> String {
    argIndex += 1
    guard argIndex < arguments.count else { fail("\(flag) needs a value") }
    return arguments[argIndex]
}
func nextInt(_ flag: String) -> Int {
    guard let n = Int(nextValue(flag)) else { fail("\(flag) needs a whole number") }
    return n
}
func nextDouble(_ flag: String) -> Double {
    guard let d = Double(nextValue(flag)) else { fail("\(flag) needs a number") }
    return d
}

while argIndex < arguments.count {
    let arg = arguments[argIndex]
    switch arg {
    case "--app": appQuery = nextValue(arg)
    case "--pid": pidArg = pid_t(nextInt(arg))
    case "--frontmost": break
    case "--delay": delay = nextDouble(arg)
    case "--out": outFile = nextValue(arg)
    case "--out-dir": outDir = nextValue(arg)
    case "--apps":
        benchApps = nextValue(arg).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    case "--repeat": repeatCount = max(1, nextInt(arg))
    case "--focused-window": opts.focusedWindowOnly = true
    case "--menubar": opts.includeMenuBar = true
    case "--visible-only": opts.visibleOnly = true
    case "--max-depth": opts.maxDepth = nextInt(arg)
    case "--max-elements": opts.maxElements = nextInt(arg)
    case "--no-values": opts.includeValues = false
    case "--no-actions": opts.includeActions = false
    case "--styles": opts.includeStyles = true
    case "--timeout": timeout = Float(nextDouble(arg))
    case "--electron": enable.electron = true
    case "--no-electron": benchElectron = false
    case "--enhanced-ui": enable.enhancedUI = true
    case "--settle": enable.settle = nextDouble(arg)
    case "--seconds": watchSeconds = nextDouble(arg)
    case "--quiet": quiet = true
    case "--no-prompt": prompt = false
    case "-h", "--help": print(usage); exit(0)
    default: fail("unknown option \(arg)")
    }
    argIndex += 1
}

// MARK: - Helpers

func requireTrust() {
    guard isTrusted(prompt: prompt) else {
        eprint("""
        Accessibility permission is missing.
        Open System Settings > Privacy & Security > Accessibility, enable the app you're
        running this from (Terminal, iTerm, VS Code...), then quit and reopen it and run again.
        """)
        exit(2)
    }
    // Global messaging timeout, so one hung app can't stall the run for long.
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), timeout)
}

func resolveTarget() -> NSRunningApplication {
    if let pid = pidArg {
        guard let app = NSRunningApplication(processIdentifier: pid) else { fail("no running app with pid \(pid)") }
        return app
    }
    if let query = appQuery {
        guard let app = findApp(query) else { fail("no running app matches \"\(query)\" (try `ax-explorer list`)") }
        return app
    }
    if delay > 0 {
        eprint("Switch to the app you want to capture. Capturing in \(delay) s…")
        spin(delay)
    }
    guard let app = frontmostApp() else { fail("couldn't determine the frontmost app") }
    return app
}

func writeData(_ data: Data, to path: String) {
    let url = URL(fileURLWithPath: path)
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    } catch {
        fail("couldn't write \(path): \(error.localizedDescription)")
    }
}

func fileSafe(_ name: String) -> String {
    let allowed = CharacterSet.alphanumerics
    return String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let mid = sorted.count / 2
    return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
}

// MARK: - Commands

switch command {
case "list":
    let trusted = isTrusted(prompt: false)
    print("Accessibility permission: \(trusted ? "granted" : "NOT granted")\n")
    for app in regularApps().sorted(by: { ($0.localizedName ?? "") < ($1.localizedName ?? "") }) {
        let pid = String(app.processIdentifier).padding(toLength: 7, withPad: " ", startingAt: 0)
        let name = (app.localizedName ?? "?").padding(toLength: 28, withPad: " ", startingAt: 0)
        print("\(pid) \(name) \(app.bundleIdentifier ?? "")")
    }

case "dump":
    requireTrust()
    let app = resolveTarget()
    let flags = applyEnableFlags(app, enable)
    let dump = dumpApp(app, opts: opts, enableFlags: flags)
    if enable.enhancedUI { resetEnhancedUI(app) }
    eprint(summaryLine(dump))
    do {
        let data = try encodeJSON(dump)
        if let outFile {
            writeData(data, to: outFile)
            eprint("Wrote \(outFile)")
        } else {
            FileHandle.standardOutput.write(data)
            print("")
        }
    } catch {
        fail("couldn't encode JSON: \(error.localizedDescription)")
    }

case "bench":
    requireTrust()
    var rows: [String] = []
    rows.append("| App | Windows | Elements | Max depth | Cold read (ms) | Warm read, median (ms) | AX calls | Errors | Timeouts | Regions needing pixels | Pixel area (largest window) | Styled text (elements / unique / ms) | Top roles |")
    rows.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |")

    for name in benchApps {
        guard let app = findApp(name) else {
            eprint("\(name): not running, skipped")
            rows.append("| \(name) | not running | | | | | | | | | | | |")
            continue
        }
        var benchEnable = enable
        benchEnable.electron = benchElectron || enable.electron
        let flags = applyEnableFlags(app, benchEnable)

        var readTimes: [Double] = []
        var last: AppDump? = nil
        for _ in 0..<repeatCount {
            let dump = dumpApp(app, opts: opts, enableFlags: flags)
            readTimes.append(dump.totals.readMs)
            last = dump
        }
        if benchEnable.enhancedUI { resetEnhancedUI(app) }
        guard let dump = last else { continue }

        let path = (outDir as NSString).appendingPathComponent("\(fileSafe(dump.app)).json")
        if let data = try? encodeJSON(dump) { writeData(data, to: path) }
        eprint(summaryLine(dump))

        let t = dump.totals
        let cold = readTimes.first ?? 0
        let warm = readTimes.count > 1 ? round1(median(Array(readTimes.dropFirst()))) : cold
        let depth = dump.windows.map(\.maxDepth).max() ?? 0
        let largest = dump.windows.max(by: { $0.elements < $1.elements })
        let pixelArea = largest?.needsPixelsAreaRatio.map { "\(Int(($0 * 100).rounded()))%" } ?? "n/a"
        let styles = t.styledElements.map { "\($0) / \(t.uniqueStyles ?? 0) / \(t.styleMs ?? 0)" } ?? "off"
        let topRoles = t.roleCounts.sorted { $0.value > $1.value }.prefix(5)
            .map { "\($0.key.replacingOccurrences(of: "AX", with: "")) \($0.value)" }
            .joined(separator: ", ")
        rows.append("| \(dump.app) | \(dump.windows.count) | \(t.elements) | \(depth) | \(cold) | \(warm) | \(t.axCalls) | \(t.axErrors) | \(t.axTimeouts) | \(t.needsPixelsRegions) | \(pixelArea) | \(styles) | \(topRoles) |")
    }

    let host = ProcessInfo.processInfo
    var report = "# AX explorer benchmark\n\n"
    report += "- Captured: \(ISO8601DateFormatter().string(from: Date()))\n"
    report += "- macOS: \(host.operatingSystemVersionString)\n"
    report += "- Runs per app: \(repeatCount) (cold = first run, warm = median of the rest)\n"
    report += "- Options: \(opts.summary.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: ", "))\n\n"
    report += rows.joined(separator: "\n") + "\n"

    let summaryPath = (outDir as NSString).appendingPathComponent("summary.md")
    writeData(report.data(using: .utf8)!, to: summaryPath)
    print(report)
    eprint("Wrote \(summaryPath) and one JSON file per app in \(outDir)/")

case "watch":
    requireTrust()
    let app = resolveTarget()
    runWatch(app, seconds: watchSeconds, quiet: quiet)

default:
    fail("unknown command \(command)")
}
