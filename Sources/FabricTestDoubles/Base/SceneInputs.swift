package import FabricAccount
package import FabricCore
package import FabricNotify

/// A presenter with permission that delivers nothing and counts its adds.
package actor QuietPresenter: NotificationPresenter {
    /// The number of adds.
    package private(set) var adds = 0

    /// No adds yet.
    package init() {}

    /// Authorized.
    package func authorization() async -> PresenterAuthorization {
        .authorized
    }

    /// Already authorized; never shows a prompt.
    package func requestAuthorization() async -> AuthorizationRequestOutcome {
        .granted
    }

    /// Nothing delivered.
    package func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        []
    }

    /// Counts the add.
    package func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        adds += 1
    }

    /// Nothing to remove.
    package func remove(_ identifiers: [NotificationIdentifier]) async {}
}

/// This Mac, with fixed answers.
package struct SceneHostIdentity: HostIdentitySource {
    /// A stable identity shared by the simulated Macs.
    package init() {}

    /// A fixed host UUID.
    package func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x12, count: 16))
    }

    /// A fixed boot session.
    package func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x21, count: 16))
    }
}

/// Input happened a second ago, always.
package struct RecentInput: InputIdleSource {
    /// Input is always recent.
    package init() {}

    /// One second.
    package func idleNow() -> Duration {
        .seconds(1)
    }
}
