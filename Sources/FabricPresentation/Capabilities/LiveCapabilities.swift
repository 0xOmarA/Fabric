internal import Observation

/// One account's capabilities as the window's models read them (ES 1.4.7; ES 1.8.11's "Capabilities" row): built from
/// the registry row's access and the stored server facts, and replaced when either changes (`accountsChanged`, a
/// `serverFacts` mark), so the models of a guest that upgrades offer a member's actions without being built again.
///
/// Every model that offers an action asks it at the moment it offers or performs the action; a value captured earlier
/// would keep offering a guest's list after the upgrade, or a member's after a wrong first read.
///
/// ```swift
/// let capabilities = LiveCapabilities(AccountCapabilities(access: row.access, versions: facts.versions))
/// if capabilities.availability(of: .createRoom) == .needsFullAccount { explain(.createRoom) }
/// ```
package final class LiveCapabilities: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The capabilities now.
    private var stored: AccountCapabilities

    /// The capabilities starting as `initial`.
    package init(_ initial: AccountCapabilities) {
        stored = initial
    }

    /// The capabilities now.
    package var current: AccountCapabilities {
        registrar.access(self, keyPath: \.current)
        return stored
    }

    /// Whether `action` is offered now, or why not.
    package func availability(of action: AccountAction) -> ActionAvailability {
        current.availability(of: action)
    }

    /// Whether `action` is offered now.
    package func offers(_ action: AccountAction) -> Bool {
        availability(of: action) == .offered
    }

    /// Takes the capabilities a new registry row or new server facts give; an unchanged value notifies nobody.
    package func update(_ capabilities: AccountCapabilities) {
        guard capabilities != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.current) {
            stored = capabilities
        }
    }
}
