// Resume (D33): a session that drops without saying goodbye is parked under its resume token with what
// it had subscribed. A reconnect that presents the token (in an authenticated Hello from the same
// device) gets the subscriptions back, and the host replays the patches the client missed instead of
// sending snapshots; windows whose gap the host no longer covers get a snapshot.

import Foundation
import MLProtocol
import Security

public struct ParkedSession {
    public let deviceID: String
    public let subscriptions: [UInt32: MLSubscribe]
    public let expires: Date
}

public final class ResumeStore {
    /// How long a dropped session can be resumed. Longer gaps start a new session (snapshots).
    public static let lifetime: TimeInterval = 120
    private var parked: [Data: ParkedSession] = [:]

    public init() {}

    public func park(token: Data, deviceID: String, subscriptions: [UInt32: MLSubscribe], now: Date = Date()) {
        parked[token] = ParkedSession(deviceID: deviceID, subscriptions: subscriptions, expires: now.addingTimeInterval(Self.lifetime))
    }

    /// The parked session for this token, once: a token works for one reconnect, which gets a new one.
    public func take(token: Data, deviceID: String, now: Date = Date()) -> ParkedSession? {
        guard let p = parked[token], p.deviceID == deviceID else { return nil }   // a token is no use to another device
        parked[token] = nil
        return p.expires > now ? p : nil
    }

    /// Drops expired sessions; returns their tokens.
    @discardableResult
    public func expire(now: Date = Date()) -> [Data] {
        let gone = parked.filter { $0.value.expires <= now }.map(\.key)
        gone.forEach { parked[$0] = nil }
        return gone
    }

    public var count: Int { parked.count }

    public static func newToken() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }
}
