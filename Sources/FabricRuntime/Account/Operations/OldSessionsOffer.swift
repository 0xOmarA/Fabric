package import FabricAccount
package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricStore
internal import os

/// The old sessions of this Mac that Settings › Accounts offers for removal (EI 1.12 `retiredSessionsOffered`, ES
/// 1.8.11; PLAN W12.5): the devices of the user's retired stores on this Mac other than this one, while the item waits
/// for the user. Once the user answered (`edge.deviceManagement`'s `answerOldSessions`), or when no such device exists,
/// nothing is offered.
///
/// The devices come from the registry (`RetiredStores`), the item's state from the account's store, both read without
/// ownership, as the settings pane reads them.
///
/// ```swift
/// let offer = OldSessionsOffer(own: own, registry: registry, paths: paths, homeserver: homeserver, readers: surface.readers)
/// let old = await offer.devices()
/// ```
package struct OldSessionsOffer: Sendable {
    /// This device.
    private let own: OwnDevice
    /// The registry the retired accounts are read from.
    private let registry: AccountRegistry
    /// The data root.
    private let paths: FabricPaths
    /// The account's homeserver.
    private let homeserver: HomeserverURL
    /// The account's readers, for the checklist.
    private let readers: ReaderPool

    /// The offer of `own`'s account on `homeserver`, read from `registry` under `paths` and the account's `readers`.
    package init(own: OwnDevice, registry: AccountRegistry, paths: FabricPaths, homeserver: HomeserverURL, readers: ReaderPool) {
        self.own = own
        self.registry = registry
        self.paths = paths
        self.homeserver = homeserver
        self.readers = readers
    }

    /// The old devices offered now, in registry order; none once the offer was answered or when it cannot be read.
    package func devices() async -> [DeviceId] {
        let waiting: Bool
        do {
            waiting = try await readers.read { snapshot throws(StoreFailure) in
                try DeviceBootstrap.rows(in: snapshot).contains { $0.item == .retiredSessionsOffered && $0.state == .pending }
            }.value
        } catch {
            Log.ui.error("the old-sessions offer could not be read: \(String(describing: error), privacy: .public)")
            return []
        }
        guard waiting else {
            return []
        }
        do throws(RegistryFailure) {
            return try await RetiredStores.of(user: own.user, on: homeserver, in: registry, paths: paths).devices(except: own.device)
        } catch {
            Log.ui.error("the retired accounts could not be read: \(String(describing: error), privacy: .public)")
            return []
        }
    }
}
