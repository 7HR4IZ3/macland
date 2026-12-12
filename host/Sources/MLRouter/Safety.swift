// Safety checks before an action reaches an app (D77, docs/action-router.md §8): a per-app rate limit so
// a glitch can't run away, and a second check on destructive labels, which the phone must have confirmed
// (D60). Excluded apps (D27) are refused by the host before this.

import Foundation
import MLProtocol

/// About 20 actions a second per app, with a burst of 20 (token bucket).
public final class RateLimiter {
    public let perSecond: Double
    public let burst: Double
    private var buckets: [Int32: (tokens: Double, at: TimeInterval)] = [:]

    public init(perSecond: Double = 20, burst: Double = 20) { self.perSecond = perSecond; self.burst = burst }

    /// Takes one token for `app`; false when it has none left.
    public func allow(_ app: Int32, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        var b = buckets[app] ?? (burst, now)
        b.tokens = min(burst, b.tokens + (now - b.at) * perSecond)
        b.at = now
        guard b.tokens >= 1 else { buckets[app] = b; return false }
        b.tokens -= 1
        buckets[app] = b
        return true
    }

    public func forget(_ app: Int32) { buckets[app] = nil }
}

public enum Safety {
    /// Labels that destroy or discard something, as the first words of a control's label (lowercase,
    /// English for now; localized lists later). "Delete", "Delete Note…" and "Move to Trash" match;
    /// "Deleted Items" doesn't.
    public static let destructive: [String] = [
        "delete", "erase", "quit", "don't save", "do not save", "discard", "move to bin", "move to trash",
        "empty bin", "empty trash", "remove", "uninstall", "reset", "revert", "replace", "overwrite",
        "shut down", "restart", "log out", "sign out", "format", "force quit", "clear history",
    ]

    /// Whether a label names a destructive action.
    public static func isDestructive(_ label: String?) -> Bool {
        guard var l = label?.lowercased().trimmingCharacters(in: .whitespaces), !l.isEmpty else { return false }
        l = l.replacingOccurrences(of: "’", with: "'")
        while let last = l.last, last == "…" || last == "." { l.removeLast() }
        return destructive.contains { l == $0 || l.hasPrefix($0 + " ") }
    }

    /// Actions that trigger a control (a press, a menu pick): the ones a destructive label makes risky.
    public static func triggers(_ type: MLActionType) -> Bool {
        type == .press || type == .open || type == .confirm
    }
}
