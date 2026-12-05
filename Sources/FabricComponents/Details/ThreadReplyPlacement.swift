package import AppKit

/// Fits the thread's measured rows and composer into one pane without exposing a provisional editor.
nonisolated package struct ThreadReplyPlacement {
    /// The viewport available to the thread's first prepared screen.
    package let capacity: CGFloat
    /// The measured root or reply viewport, `top` under the top of the pane.
    package let transcript: CGRect
    /// The editor's frame after the rows it follows have been measured.
    package let editor: CGRect
    /// The part under the root available for the delayed reply skeleton.
    package let placeholder: CGRect
    /// Whether the editor is ready for pointer and keyboard focus.
    package let showsEditor: Bool

    /// While the first replies are prepared, their placeholder can use the spare viewport above the editor's foot. The
    /// rows start `top` under the pane's top, which stays clear.
    package init(size: CGSize, editorHeight: CGFloat, gap: CGFloat, rowsHeight: CGFloat, preparing: Bool, top: CGFloat = 0) {
        capacity = max(size.height - top - editorHeight - gap, 0)
        let list = rowsHeight > 0 ? min(rowsHeight, capacity) : capacity
        transcript = CGRect(x: 0, y: size.height - top - list, width: size.width, height: list)
        editor = CGRect(x: 0, y: capacity - list, width: size.width, height: editorHeight)
        let spare = capacity - list
        placeholder = CGRect(x: 0, y: transcript.minY - spare, width: size.width, height: spare)
        showsEditor = !preparing
    }
}
