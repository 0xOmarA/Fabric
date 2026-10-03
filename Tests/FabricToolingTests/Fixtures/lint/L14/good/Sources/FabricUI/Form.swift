import SwiftUI

/// A form of labelled controls.
struct Form: View {
    var body: some View {
        Button("Save") {}
        Toggle("Notify", isOn: .constant(true))
        Button(action: {}) {
            Image(systemName: "trash")
        }
        .accessibilityLabel("Delete")
    }
}
