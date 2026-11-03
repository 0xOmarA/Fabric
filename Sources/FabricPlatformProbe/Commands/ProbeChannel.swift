internal import Foundation

/// The distributed notifications that connect the suite and the probe processes of one bundle.
///
/// The suite cannot pass arguments to a launchd-spawned process, so it talks to every probe role through
/// `DistributedNotificationCenter`, the same mechanism Fabric's process signals use (backbone F13); receiving one
/// in the headless role is itself what PN-P4 checks. Names carry the bundle identifier so two scratch bundles
/// never hear each other.
enum ProbeChannel {
    /// Commands from the suite (`ProbeRequest.decode`).
    static func commands(of bundleIdentifier: String) -> Notification.Name {
        Notification.Name("\(bundleIdentifier).probe.command")
    }

    /// The process signal of the direct calls (`PlatformCallOperations`), posted by one role to the other (PN-P4).
    static func signal(of bundleIdentifier: String) -> Notification.Name {
        Notification.Name("\(bundleIdentifier).probe.signal")
    }

    /// A relayed activation, posted by an activator instance to the running UI role (`sequence`).
    static func activation(of bundleIdentifier: String) -> Notification.Name {
        Notification.Name("\(bundleIdentifier).probe.activation")
    }

    /// Commands to the glass probe shell (`GlassShellRole`): `command`, an optional `argument` and a `token`.
    static func glass(of bundleIdentifier: String) -> Notification.Name {
        Notification.Name("\(bundleIdentifier).probe.glass")
    }
}

/// Observes one distributed notification on the main thread and hands its string `userInfo` to a handler.
///
/// Observers use `.deliverImmediately`, as the agent's do (PN 1.2.4), so a process in the background still
/// receives them at once. The listener must stay alive for as long as it should observe.
@MainActor
final class DistributedListener: NSObject {
    /// What to do with each notification's `userInfo` (non-string values are dropped).
    private let handler: @MainActor ([String: String]) -> Void

    /// Starts observing `name` at once.
    init(name: Notification.Name, handler: @escaping @MainActor ([String: String]) -> Void) {
        self.handler = handler
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(received(_:)), name: name, object: nil, suspensionBehavior: .deliverImmediately)
    }

    /// The observer callback; distributed notifications arrive on the run loop of the observing (main) thread.
    @objc private func received(_ notification: Notification) {
        let userInfo = notification.userInfo ?? [:]
        let strings = Dictionary(uniqueKeysWithValues: userInfo.compactMap { entry -> (String, String)? in
            guard let key = entry.key as? String, let value = entry.value as? String else {
                return nil
            }
            return (key, value)
        })
        handler(strings)
    }
}
