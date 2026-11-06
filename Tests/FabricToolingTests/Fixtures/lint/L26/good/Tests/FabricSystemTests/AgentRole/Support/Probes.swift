import CoreGraphics

/// The windows a process owns.
enum Probes {
    /// The count.
    static func count() -> Int {
        (CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [Any])?.count ?? 0
    }
}
