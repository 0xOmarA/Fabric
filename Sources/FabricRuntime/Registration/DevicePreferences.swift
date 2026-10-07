package import FabricCore
internal import FabricNotify
package import FabricStore

/// The background-delivery preference and the registration stamp in `registry.sqlite` (PN 1.2.3), over a connection
/// of its own with the registry's module and PN's `device_preference` module.
///
/// The app writes both: the preference when the user changes it (every write posts `agentStatusChanged`, which makes a
/// dormant agent re-read it), the stamp before every `register()` (no signal: the only agent that must read a new stamp
/// is the one that registration starts, and it reads the stamp at launch). The agent only reads them.
///
/// ```swift
/// let preferences = try await DevicePreferences.open(paths, profile: .agent, signals: signals)
/// if case .known(.off) = try await preferences.backgroundDelivery() { stayDormant() }
/// ```
package actor DevicePreferences {
    /// The database.
    private let database: SharedDatabase
    /// Where `agentStatusChanged` is posted.
    private let signals: any ProcessSignals

    /// Opens (creating the module's tables if missing) `registry.sqlite` under `paths`.
    package static func open(_ paths: FabricPaths, profile: ConnectionProfile, signals: any ProcessSignals) async throws(StoreFailure)
        -> DevicePreferences
    {
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.registryWithDevicePreference
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "registry module set: \(error)"))
        }
        let opening = try await SharedDatabase.open(paths.registry, kind: .registry, modules: modules, profile: profile)
        return DevicePreferences(database: opening.database, signals: signals)
    }

    /// Preferences over an open database.
    private init(database: SharedDatabase, signals: any ProcessSignals) {
        self.database = database
        self.signals = signals
    }

    /// The preference; `on` while no row exists.
    package func backgroundDelivery() async throws(StoreFailure) -> PreferenceReading {
        let code = try await database.read { txn throws(StoreFailure) in
            try txn.query(PreferenceQuery.current, NoBindings()).first
        }
        guard let code else {
            return .known(.on)
        }
        return BackgroundDeliveryPreference(rawValue: code).map(PreferenceReading.known) ?? .unrecognized(code)
    }

    /// Writes the preference and posts `agentStatusChanged`.
    package func setBackgroundDelivery(_ preference: BackgroundDeliveryPreference) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(PreferenceStatement.upsert, preference.rawValue)
        }
        signals.post(.agentStatusChanged)
    }

    /// The registration stamp.
    package func stamp() async throws(StoreFailure) -> StampReading {
        let row = try await database.read { txn throws(StoreFailure) in
            try txn.query(StampQuery.current, NoBindings()).first
        }
        guard let row else {
            return .absent
        }
        return .present(RegistrationStamp(build: BuildStamp(bytes: row.build), path: BundlePath(stored: row.path)))
    }

    /// Writes the stamp; posts nothing.
    package func writeStamp(_ stamp: RegistrationStamp) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(StampStatement.upsert, Parameters(stamp.build.bytes, stamp.path.text))
        }
    }
}
