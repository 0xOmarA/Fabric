import FabricNotify
import FabricPlatform
import Testing
import UserNotifications

/// Every notification action acts for the account (a reply, a read receipt, a join or a decline, an answered call, a
/// cancelled verification), so each requires an unlocked Mac: the registered categories are read back, nothing is posted
/// and macOS is asked for nothing.
struct NotificationActionUnlockTests {
    /// Every action of every category, text input included, carries `authenticationRequired`; each category has at least
    /// one of its actions in the table, so the check reads real actions.
    @Test func everyNotificationActionNeedsAnUnlockedMac() {
        // Arrange
        let categories = NotificationCategoryTable.categories(vocabulary: .base)

        // Act
        let actions = categories.flatMap { category in category.actions.map { (category.identifier, $0) } }
        let unlocked = actions.filter { $0.1.options.contains(.authenticationRequired) }.map { "\($0.0).\($0.1.identifier)" }
        let open = actions.filter { !$0.1.options.contains(.authenticationRequired) }.map { "\($0.0).\($0.1.identifier)" }

        // Assert
        #expect(open.isEmpty, "actions a locked Mac could take: \(open)")
        #expect(unlocked.count == 14)
        #expect(actions.contains { $0.1 is UNTextInputNotificationAction && $0.1.options.contains(.authenticationRequired) })
    }
}
