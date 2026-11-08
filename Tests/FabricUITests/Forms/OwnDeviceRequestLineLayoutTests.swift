import AppKit
import FabricPresentation
import SwiftUI
import Testing

@testable import FabricUI

/// The own-device request line's geometry (DESIGN.md 3.14.8, [C36]): at every list width from the 200 pt minimum the
/// line is exactly as wide as its pane, for the long name, the unnamed device and the unsupported form, whose sentence is
/// the longest. (The design renders check where the button ends, from their sidecars.)
@MainActor
struct OwnDeviceRequestLineLayoutTests {
    /// `ownDeviceRequestLineFitsItsPane`: offered 200, 240, 300 and 420 pt, each form takes the pane's width and no more,
    /// so nothing (the button and the glyph included) is drawn outside the pane.
    @Test func ownDeviceRequestLineFitsItsPane() throws {
        // Arrange
        let lines = [
            OwnDeviceRequestLine(deviceName: "Ava Chen's iPhone 15 Pro Max for Travels", methods: .supported),
            OwnDeviceRequestLine(deviceName: nil, methods: .supported),
            OwnDeviceRequestLine(deviceName: "Work iPhone", methods: .unsupported),
            OwnDeviceRequestLine(deviceName: "Ava Chen's iPhone 15 Pro Max for Travels", methods: .unsupported),
        ]
        let widths: [CGFloat] = [200, 240, 300, 420]

        // Act
        var measured: [(String, CGFloat, CGFloat)] = []
        for line in lines {
            for width in widths {
                let view = OwnDeviceRequestLineView(line: line) { _ in }
                let size = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: OwnDeviceRequestLineView.height))
                measured.append((line.sentence, width, size.width))
            }
        }

        // Assert
        for (sentence, width, drawn) in measured {
            #expect(drawn == width, "\(sentence) at \(width) pt is \(drawn) pt wide")
        }
    }
}
