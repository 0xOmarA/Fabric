import AppKit
import FabricComponents
import FabricUI
import Testing

/// The details' own controls as a person uses them (DESIGN.md 3.13.2, 3.13.4): a click on Slack's checkbox sends the
/// state it turned to, an item picked from a select box's menu sends that item's command, and a private room's Name
/// value leaves Slack's 5 pt between its padlock and the name.
@MainActor
struct DetailsControlsClickTests {
    /// A row of `row` laid out 512 pt wide in a window, with what its controls sent.
    static func shown(_ row: DetailsRow) -> (row: DetailsRowView, window: NSWindow, sent: () -> [DetailsCommand]) {
        var commands: [DetailsCommand] = []
        let view = DetailsRowView(row: row) { commands.append($0) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 512, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        view.frame = CGRect(x: 0, y: 0, width: 512, height: view.height(forWidth: 512))
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        return (view, window, { commands })
    }

    /// Two clicks on Send Read Receipts' checkbox turn it on, then off, and each sends the state it shows then.
    @Test func checkboxClickSendsTheStateItTurnedTo() throws {
        // Arrange
        let shown = Self.shown(.toggle(title: "Send Read Receipts", isOn: false, toggle: .readReceipts))
        let checkbox = try #require(shown.row.checkbox)

        // Act
        checkbox.performClick(nil)
        let afterFirst = (checkbox.isOn, checkbox.accessibilityValue() as? Int)
        checkbox.performClick(nil)
        let afterSecond = checkbox.isOn

        // Assert
        #expect(afterFirst.0)
        #expect(afterFirst.1 == 1)
        #expect(!afterSecond)
        #expect(shown.sent() == [.toggle(.readReceipts, true), .toggle(.readReceipts, false)])
    }

    /// Picking Hide Alerts from the Notifications select box's menu sends that level; picking the second item of a row
    /// of choices sends that item's command; the box shows the level in effect.
    @Test func selectBoxMenuItemSendsItsCommand() throws {
        // Arrange
        let menu = DetailsNotificationMenu(implying: .defaultLevel(.everyMessage))
        let level = Self.shown(.notificationLevel(title: "Notifications", level: .defaultLevel(.everyMessage), menu: menu))
        let items = [
            DetailsChoiceItem(title: "Use the default", command: .keySharing(nil)),
            DetailsChoiceItem(title: "Verified devices", command: .keySharing(.verifiedDevices)),
        ]
        let choice = Self.shown(.choice(DetailsChoiceRow(title: "Send message keys to:", items: items, chosen: 0)))
        let levelBox = try #require(level.row.select)
        let choiceBox = try #require(choice.row.select)
        let hidden = try #require(menu.levels.firstIndex(of: .hidden))
        let hiddenItem = try #require(levelBox.choices.items.firstIndex { $0.tag == hidden && !$0.isSeparatorItem })

        // Act
        levelBox.choices.performActionForItem(at: hiddenItem)
        choiceBox.choices.performActionForItem(at: 1)

        // Assert
        #expect(levelBox.choice == DetailsNotificationLevel.defaultLevel(.everyMessage).title)
        #expect(level.sent() == [.notificationLevel(.hidden)])
        #expect(choice.sent() == [.keySharing(.verifiedDevices)])
    }

    /// A private room's Name value draws the padlock, then Slack's 5 pt of clear space, then "Design Review": the ink
    /// of the padlock and of the "D" are 4 to 6 pt apart.
    @Test func privateNameLeavesSlacksGapAfterThePadlock() throws {
        // Arrange
        let shown = Self.shown(.label(DetailsLabelRow(label: "Name", value: "Design Review", valueGlyph: .lock)))
        let value = try #require(shown.row.detail)
        shown.window.appearance = NSAppearance(named: .aqua)

        // Act
        let bitmap = try #require(value.bitmapImageRepForCachingDisplay(in: value.bounds))
        value.cacheDisplay(in: value.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / value.bounds.width
        var inked: [Bool] = []
        for x in 0..<bitmap.pixelsWide {
            inked.append((0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.4 })
        }
        let lockEnd = try #require(inked.firstIndex(of: true).flatMap { start in inked[start...].firstIndex(of: false) })
        let nameStart = try #require(inked[lockEnd...].firstIndex(of: true))
        let gap = CGFloat(nameStart - lockEnd) / scale

        // Assert
        #expect(gap >= 4 && gap <= 6, "\(gap) pt between the padlock and the name")
    }
}
