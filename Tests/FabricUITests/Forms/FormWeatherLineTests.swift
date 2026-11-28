import AppKit
import Testing

@testable import FabricUI

/// A form's weather line keeps its whole reason beside its remedy (C-300: the words stopped at two lines while the
/// Try Again kept its full width, so the reason for the button was cut).
@MainActor
struct FormWeatherLineTests {
    /// A reason of five lines at a narrow width is drawn whole, its every line shown, next to Try Again.
    @Test func aLongReasonWrapsWholeBesideItsRemedy() throws {
        // Arrange
        let reason = String(repeating: "The server refused this change because the room's settings could not be read. ", count: 3)
        let line = FormWeatherLine(reason, buttonTitle: "Try Again")
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 600))
        line.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: host.leadingAnchor), line.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            line.topAnchor.constraint(equalTo: host.topAnchor),
        ])

        // Act
        host.layoutSubtreeIfNeeded()
        let words = try #require(line.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        let whole = NSTextField(wrappingLabelWithString: reason)
        whole.font = words.font
        let needed = try #require(whole.cell).cellSize(forBounds: NSRect(x: 0, y: 0, width: words.frame.width, height: 10_000)).height

        // Assert
        #expect(words.frame.height >= needed - 0.5, "the reason is \(words.frame.height) pt high and needs \(needed) pt")
        #expect(line.button.map { $0.frame.maxX <= host.bounds.maxX + 0.5 } == true)
    }
}
