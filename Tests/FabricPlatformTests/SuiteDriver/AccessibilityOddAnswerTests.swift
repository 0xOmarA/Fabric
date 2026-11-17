import AppKit
import FabricPlatform
import Foundation
import Testing

/// The in-app driver's reader never forces an element's answer to a string or a list: an element that answers its
/// title, label, role, subrole, placeholder, help, identifier, children, rows, action names or custom actions with an
/// object of another kind is read as that object's text where it has one (a number, an attributed string) and as absent
/// otherwise, and the driver answers instead of ending the app. Row B21's test copy died on 2026-11-17 when an element
/// answered a title that Swift's bridge to `String` could not take (an Objective-C exception, SIGABRT).
@MainActor
struct AccessibilityOddAnswerTests {
    /// An element whose every answer is an object of the wrong kind, sent by the same selectors AppKit's clients send.
    final class OddElement: NSObject {
        @objc(accessibilityRole) func oddRole() -> Any { NSNumber(value: 3) }
        @objc(accessibilitySubrole) func oddSubrole() -> Any { NSDate(timeIntervalSince1970: 0) }
        @objc(accessibilityTitle) func oddTitle() -> Any { NSNumber(value: 42) }
        @objc(accessibilityLabel) func oddLabel() -> Any { NSAttributedString(string: "styled label") }
        @objc(accessibilityValue) func oddValue() -> Any { NSArray(array: ["not", "text"]) }
        @objc(accessibilityPlaceholderValue) func oddPlaceholder() -> Any { NSDictionary(dictionary: ["a": 1]) }
        @objc(accessibilityHelp) func oddHelp() -> Any { NSArray(array: [1, 2]) }
        @objc(accessibilityIdentifier) func oddIdentifier() -> Any { NSDate(timeIntervalSince1970: 0) }
        @objc(accessibilityChildren) func oddChildren() -> Any { NSString(string: "not a list") }
        @objc(accessibilityRows) func oddRows() -> Any { NSNumber(value: 7) }
        @objc(accessibilityCustomActions) func oddActions() -> Any { NSArray(array: ["not an action", NSNumber(value: 1)]) }
    }

    /// Each text attribute reads as the text the object has, or as absent; nothing raises.
    @Test func everyTextAttributeOfTheWrongKindIsReadSafely() throws {
        // Arrange
        let element = try #require(AccessibilityElement(OddElement()))

        // Act
        let read = (
            role: element.role, subrole: element.subrole, title: element.title, label: element.label, value: element.value,
            placeholder: element.placeholder, help: element.help, identifier: element.identifier, labels: element.labels
        )

        // Assert
        #expect(read.role == "3")
        #expect(read.subrole.isEmpty)
        #expect(read.title == "42")
        #expect(read.label == "styled label")
        #expect(read.value.isEmpty)
        #expect(read.placeholder.isEmpty)
        #expect(read.help.isEmpty)
        #expect(read.identifier.isEmpty)
        #expect(read.labels == ["42", "styled label"])
    }

    /// Children, rows, action names and custom actions of the wrong kind read as none.
    @Test func listsOfTheWrongKindReadAsNone() throws {
        // Arrange
        let element = try #require(AccessibilityElement(OddElement()))

        // Act
        let children = element.children.count
        let declared = element.declaredChildren
        let actions = element.actions

        // Assert
        #expect(children == 0)
        #expect(declared.isEmpty)
        #expect(actions.isEmpty)
    }
}
