package import SwiftUI

/// Holds the focus binding shared by a Settings editor and its supplied chrome.
package struct FocusedTextInput<Editor: View>: View {
    /// Builds the actual native editor and its chrome with one source of focus state.
    private let editor: (Binding<Bool>) -> Editor
    /// Whether this editor currently owns keyboard focus, as its native field says (a `FocusState` takes no write from
    /// an AppKit field, which no `.focused` binds, so the chrome never drew its focus look).
    @State private var focused = false

    /// Hosts an ordinary, fillable or secure editor without owning its text.
    package init(@ViewBuilder editor: @escaping (Binding<Bool>) -> Editor) {
        self.editor = editor
    }

    /// The same binding governs native editing and the border.
    package var body: some View {
        editor($focused)
    }
}
