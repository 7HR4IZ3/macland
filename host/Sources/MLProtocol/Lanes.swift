// Frame lanes and protocol version (D29, D96). Generated message types come from Proto/ via the
// swift-protobuf build plugin (MLNode, MLPatch, MLAction, …).

/// Frame lanes, highest priority first (lanes.proto).
public enum Lane: UInt8, CaseIterable, Sendable {
    case action = 0
    case fast = 1
    case control = 2
    case patch = 3
    case snapshot = 4
    case blob = 5
    case video = 6

    /// Snapshots, blobs and video frames may be split into ≤ 16 KB chunks (D29, D138).
    public var isChunked: Bool { self == .snapshot || self == .blob || self == .video }
}

/// Protocol version spoken by this build (D96).
public enum ProtocolInfo {
    public static let major: UInt32 = 1
    public static let minor: UInt32 = 0
    public static let maxChunkBytes = 16 * 1024
}
