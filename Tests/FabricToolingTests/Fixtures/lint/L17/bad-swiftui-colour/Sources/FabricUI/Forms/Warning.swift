import SwiftUI

/// A warning in a colour named in place.
struct Warning: View {
    /// The warning.
    var body: some View {
        Text("Careful").foregroundStyle(Color.orange)
    }
}
