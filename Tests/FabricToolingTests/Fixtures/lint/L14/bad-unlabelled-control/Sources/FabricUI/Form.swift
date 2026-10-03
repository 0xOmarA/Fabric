import SwiftUI

/// A form with an icon-only button.
struct Form: View {
    var body: some View {
        Button(action: {}) {
            Image(systemName: "trash")
        }
    }
}
