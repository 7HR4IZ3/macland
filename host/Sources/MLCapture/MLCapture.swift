// Capture (docs/capture.md, D20–D27): window list, per-app serial queues for AX calls,
// notifications + after-action + background checks, stable IDs, diffing, pruning,
// styles and colour sampling, pixel patches. Phase 2.
//
// Threading rule (D101): AX calls run on one plain serial DispatchQueue per app,
// never on Swift's cooperative pool.

import Foundation

public enum MLCaptureInfo {
    public static let module = "MLCapture"
}
