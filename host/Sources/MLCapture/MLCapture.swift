// Capture (docs/capture.md, D20–D27): window list (Windows.swift), AX reads (AXReader), stable IDs
// (IDAssigner), diffs (TreeDiff) and per-window revisions (WindowTracker).
//
// Threading rule (D101): AX calls run on one plain serial DispatchQueue per app (AppQueues),
// never on Swift's cooperative pool.

public enum MLCaptureInfo {
    public static let module = "MLCapture"
}
