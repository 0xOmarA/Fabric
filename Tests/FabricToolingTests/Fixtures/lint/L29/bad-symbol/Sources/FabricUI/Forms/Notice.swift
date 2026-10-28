import SwiftUI

/// A notice with a symbol named in place.
struct Notice: View {
    /// The notice.
    var body: some View {
        Label("Offline", systemImage: "wifi.slash")
    }
}
