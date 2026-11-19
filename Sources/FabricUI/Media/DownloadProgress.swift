internal import FabricPresentation

/// The viewer's progress of `received` bytes of `expected`: the fraction when the size is known, nil otherwise.
nonisolated func downloadFraction(received: Int64, expected: Int64?) -> MediaViewerProgress {
    guard let expected, expected > 0 else {
        return .downloading(nil)
    }
    return .downloading(min(max(Double(received) / Double(expected), 0), 1))
}
