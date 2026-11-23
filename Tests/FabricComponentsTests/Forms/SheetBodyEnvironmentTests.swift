import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Rows in a sheet's body leave no Settings gap under themselves: the sheet's own gaps space them, so the last row sits
/// as far above the footer in every sheet.
@MainActor
struct SheetBodyEnvironmentTests {
    /// The shell's body says it is a sheet body; the same row outside a sheet hears that it is not, and the footer is not
    /// part of the body.
    @Test func rowsHearThatTheySitInASheetBody() {
        // Arrange
        let heard = Heard()
        let sheet = SheetShell("Set Up Recovery", size: .standard) {
            Text("Set Up Recovery")
        } close: {
            Button("×") {}
        } content: {
            Probe(name: "body", heard: heard)
        } footer: {
            Probe(name: "footer", heard: heard)
        }
        let pane = VStack { Probe(name: "pane", heard: heard) }

        // Act
        for root in [AnyView(sheet), AnyView(pane)] {
            let host = NSHostingView(rootView: root)
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
        }

        // Assert
        #expect(heard.values["body"] == true)
        #expect(heard.values["footer"] == false)
        #expect(heard.values["pane"] == false)
    }

    /// What each probe heard.
    @MainActor final class Heard {
        /// The environment value per probe.
        var values: [String: Bool] = [:]
    }

    /// Records the environment value it is drawn with.
    private struct Probe: View {
        /// The probe's name.
        let name: String
        /// Where it records.
        let heard: Heard
        /// The value under test.
        @Environment(\.isInSheetBody) private var inSheet

        /// A small text, recording as it is drawn.
        var body: some View {
            heard.values[name] = inSheet
            return Text(name)
        }
    }
}
