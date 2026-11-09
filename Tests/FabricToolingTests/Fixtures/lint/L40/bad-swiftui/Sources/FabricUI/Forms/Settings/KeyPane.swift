import SwiftUI

/// A pane of an account whose sheets are its own view state, out of the scope's reach.
struct KeyPane: View {
    /// The sheet shown.
    @State private var sheet: KeySheet?
    /// Whether the alert shows.
    @State private var asking = false

    /// The pane.
    var body: some View {
        Text("keys")
            .sheet(item: $sheet) { _ in Text("sheet") }
            .sheet(isPresented: Binding(get: { sheet != nil }, set: { if !$0 { sheet = nil } })) { Text("repair") }
            .alert(Text("Turn off?"), isPresented: $asking) {}
            .popover(isPresented: $asking) { Text("popover") }
            .confirmationDialog("Remove?", isPresented: $asking) {}
            .fileImporter(isPresented: $asking, allowedContentTypes: []) { _ in }
            .fileExporter(isPresented: $asking, document: nil as KeyFile?, contentType: .data) { _ in }
    }

    /// The controls of the card: an enum case named like a modifier is no presentation.
    var controls: [KeyControl] {
        [.sheet("Enter Recovery Key…", .enterRecovery), .alert(KeyCopy.title)]
    }
}
