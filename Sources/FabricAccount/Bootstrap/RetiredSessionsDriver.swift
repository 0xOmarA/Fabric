package import FabricCore
package import FabricStore

/// The `retiredSessionsOffered` item of the bootstrap checklist (EI 1.12): the user's old devices of retired
/// stores are offered for removal, which the user accepts (an `account.deleteDevices` intent, with UIA) or
/// declines.
///
/// The devices are found in the registry before the evaluation's transaction (`RetiredStores`), since the
/// registry is another database. With none to offer the item is done at once; otherwise it waits for the user,
/// and the settings sheet records `done` once the offer was answered (`DeviceBootstrap.record`).
///
/// ```swift
/// let retired = try await RetiredStores.of(user: user, on: homeserver, in: registry, paths: paths)
/// let drivers = BootstrapDrivers([RetiredSessionsDriver(offering: retired.devices(except: device)), ...])
/// ```
package struct RetiredSessionsDriver: BootstrapItemDriver {
    /// The devices to offer.
    package let devices: [DeviceId]

    /// A driver offering `devices`.
    package init(offering devices: [DeviceId]) {
        self.devices = devices
    }

    /// `retiredSessionsOffered`.
    package var item: BootstrapItem { .retiredSessionsOffered }

    /// Met when no retired device is left to offer.
    package func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition {
        devices.isEmpty ? .met : .unmet
    }

    /// The offer waits for the user.
    package func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart {
        .awaitingUser
    }
}
