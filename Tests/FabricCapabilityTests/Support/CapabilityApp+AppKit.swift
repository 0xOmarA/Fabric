import AppKit
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricTestTime
import Foundation
import UserNotifications

/// Where macOS calls into the composed app (PLAN W15.2): AppKit through the application delegate the role's interface
/// installs (`AppInterface.delegate`), and the notification center through the response delegate it installs
/// (`AppInterface.responses`). The test stands where the system stands and calls the same delegates, so what they hand
/// the role's task and the router is the shipping wiring.
extension CapabilityApp {
    /// The user switches to Fabric: AppKit tells the application delegate the app became active.
    func activate() async {
        let delegate = interface.delegate
        await act { delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification)) }
    }

    /// `urls` are opened with Fabric (an `x-fabric-open:` link, the relay's launch): AppKit hands them to the application
    /// delegate.
    func open(urls: [URL]) async {
        let delegate = interface.delegate
        await act { delegate.application(NSApplication.shared, open: urls) }
    }

    /// The user answers the notification `request` posted with `action` (a click on it by default): the notification
    /// center hands the response to the app's response delegate, as `userNotificationCenter(_:didReceive:)` does. What
    /// the router did; nil when the response was not read as Fabric's.
    func respond(to request: PresenterRequest, action: String = UNNotificationDefaultActionIdentifier) async -> ResponseOutcome? {
        let fields = ResponseFields(
            identifier: request.identifier.rawValue, category: request.category.rawValue, action: action, reply: .none,
            activation: .present(request.activation.text))
        let responses = interface.responses
        let answer: @MainActor () async -> ResponseOutcome? = { await responses.respond(to: fields) }
        return await time.activity.root("capability.response", operation: answer).value
    }
}
