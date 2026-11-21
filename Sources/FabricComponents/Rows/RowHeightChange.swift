internal import AppKit

/// A width change lays out native table rows and their content in one frame.
@MainActor
public enum RowHeightChange {
    /// A view-based table would otherwise animate a height update while its content is already at the new width.
    public static func commit(_ apply: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            apply()
        }
    }
}
