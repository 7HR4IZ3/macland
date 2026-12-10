// Composition (D101): subscriptions and detail levels, window list, resize budget,
// privacy (excluded apps, indicator, pause). Used by the menu bar app in App/.

import MLProtocol

public enum MLHostCoreInfo {
    public static var protocolVersion: String { "\(ProtocolInfo.major).\(ProtocolInfo.minor)" }
}
