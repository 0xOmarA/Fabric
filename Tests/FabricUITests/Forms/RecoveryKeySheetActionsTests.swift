import AppKit
import FabricComponents
import FabricPlatform
@testable import FabricUI
import SwiftUI
import Testing

/// Where the encryption strip's closing buttons sit (N28M-23): in a sheet, at its trailing edge, where every other sheet
/// of the app puts its buttons; under a Settings section, at the leading edge, as the section's rows put theirs.
@MainActor
@Suite(.serialized)
struct RecoveryKeySheetActionsTests {
    /// Mistake: the Your recovery key sheet drew Later and I Saved It at its left under the field (the Settings strip's
    /// placement carried into the sheet). Fails if the strip's actions keep to the leading edge in a sheet, or leave it
    /// under a Settings section. Both rows are drawn in windows made alike, so their places compare directly: at the
    /// trailing edge in the sheet I Saved It starts more than half the row's width further right than under a section.
    @Test func theStripsActionsSitAtASheetsTrailingEdgeAndAPanesLeadingEdge() async throws {
        // Arrange
        let width: CGFloat = 480

        // Act
        let inSheet = try await Self.frame(of: SecurityCopy.recoveryKeySaved, width: width, inSheet: true)
        let inPane = try await Self.frame(of: SecurityCopy.recoveryKeySaved, width: width, inSheet: false)

        // Assert
        #expect(inSheet.minX - inPane.minX > width / 2, "I Saved It at \(inSheet.minX) in a sheet, \(inPane.minX) under a section")
    }

    /// The frame Accessibility reports for the button named `name` in the strip's action row, `width` wide, in a sheet's body or not.
    static func frame(of name: String, width: CGFloat, inSheet: Bool) async throws -> CGRect {
        let row = HStack(spacing: PrefsButtonRow.spacing) {
            Button(SecurityCopy.later) {}.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(SecurityCopy.later)
            Button(name) {}.buttonStyle(PrefsButtonStyle(.primary)).fixedSize().accessibilityLabel(name)
        }
        .modifier(StripActionsPlacement())
        .environment(\.isInSheetBody, inSheet)
        .frame(width: width)
        let host = NSHostingView(rootView: row)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        AssistiveClient.announce()
        defer {
            AssistiveClient.withdraw()
            window.close()
        }
        _ = await VerificationStepsAccessibilityTests.treesBuilt(in: window)
        var found: CGRect?
        if let root = AccessibilityElement(window) {
            SuiteDriverCommands.walk([root], depth: 40) { node in
                if node.element.label == name, let frame = node.element.frame {
                    found = frame
                }
                return true
            }
        }
        return try #require(found, "no \(name) in the strip")
    }
}
