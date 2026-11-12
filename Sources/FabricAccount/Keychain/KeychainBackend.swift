package import FabricCore

/// The four blocking Keychain operations Fabric uses, one generic-password item at a time (EI 1.6).
///
/// Every call may block its thread indefinitely while macOS shows an access dialog (K2), so only
/// `KeyCustodian` calls a backend, on a thread of the item's own and behind a deadline. The system answer is
/// `SystemKeychain` (`KeychainCalls.swift`, the unsafe island); unit tests pass a double that answers each
/// status class, blocks, or stands for a foreign overwrite, so no unit test touches the login keychain.
///
/// ```swift
/// let backend: any KeychainBackend = SystemKeychain()
/// let custodian = KeyCustodian(backend: backend, namespace: .channel(BuildIdentity.channel), time: .system)
/// ```
package protocol KeychainBackend: Sendable {
    /// Reads the item's value; blocks while a dialog is pending.
    func read(_ item: KeychainItemName) -> KeychainRead
    /// Adds a new item; never replaces an existing one (`errSecDuplicateItem` instead).
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus
    /// Replaces the value of an existing item.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus
    /// Deletes the item.
    func delete(_ item: KeychainItemName) -> KeychainStatus
}

/// The service and account attributes that name one generic-password item (EI 1.6 "What lives where").
package struct KeychainItemName: Sendable, Hashable {
    /// `kSecAttrService`, such as `app.fabric.mac.account`.
    package let service: String
    /// `kSecAttrAccount`: the account key.
    package let account: String

    /// The item of `account` under `service`.
    package init(service: String, account: AccountKey) {
        self.service = service
        self.account = account.rawValue
    }

    /// An item that belongs to no one account (agent access's grant anchor, which holds an entry per account).
    init(service: String, label: String) {
        self.service = service
        self.account = label
    }
}

/// The prefix of every Keychain service Fabric writes, so two channels, and every opt-in test run, use items of
/// their own (backbone 1.4; EI 4.2: tests use `app.fabric.test.<uuid>` and delete them on teardown).
package struct KeychainNamespace: Sendable, Hashable {
    /// The prefix, such as `app.fabric.mac`.
    package let prefix: String

    /// The namespace of a release channel.
    package static func channel(_ channel: Channel) -> KeychainNamespace {
        KeychainNamespace(prefix: channel.keychainServicePrefix)
    }

    /// The prefix of every test run's namespace.
    private static let testRunPrefix = "app.fabric.test."

    /// The namespace of one opt-in test run: `app.fabric.test.<run>`.
    package static func testRun(_ run: String) -> KeychainNamespace {
        KeychainNamespace(prefix: testRunPrefix + run)
    }

    /// Whether this is a test run's namespace, whose items live in the run's keychain file (`ProcessKeychain`).
    package var isTestRun: Bool {
        prefix.hasPrefix(Self.testRunPrefix)
    }

    /// The sealing-key item of `account`: service `<prefix>.account`.
    package func sealingKeyItem(_ account: AccountKey) -> KeychainItemName {
        KeychainItemName(service: prefix + ".account", account: account)
    }

    /// The pending-logout item of `account`: service `<prefix>.logout` (EI 1.11).
    package func pendingLogoutItem(_ account: AccountKey) -> KeychainItemName {
        KeychainItemName(service: prefix + ".logout", account: account)
    }

    /// Agent access's grant anchor (agent access 4.3, CR-W12-51): service `<prefix>.agent-access`, account
    /// `agent-access.grant-anchor`, one item for every account's entry.
    package var grantAnchorItem: KeychainItemName {
        KeychainItemName(service: prefix + ".agent-access", label: "agent-access.grant-anchor")
    }

    /// A namespace with `prefix`.
    private init(prefix: String) {
        self.prefix = prefix
    }
}

/// What a blocking read returned.
package enum KeychainRead: Sendable {
    /// The item exists; its value.
    case found(SecretBytes)
    /// The call returned a status other than success.
    case failed(KeychainStatus)
}

/// An `OSStatus` returned by a Keychain call, classified by the one table of EI 1.6.
package struct KeychainStatus: Sendable, Hashable, CustomStringConvertible {
    /// The raw status.
    package let code: Int32

    /// A status from its raw value.
    package init(_ code: Int32) {
        self.code = code
    }

    /// `errSecSuccess`.
    package static let success = KeychainStatus(0)
    /// `errSecItemNotFound`: the keychain searched and found nothing.
    package static let itemNotFound = KeychainStatus(-25300)
    /// `errSecDuplicateItem`: an add found an existing item and replaced nothing.
    package static let duplicateItem = KeychainStatus(-25299)
    /// `errSecInteractionNotAllowed`: no UI session, for example before login completes.
    package static let interactionNotAllowed = KeychainStatus(-25308)
    /// `errSecAuthFailed`: the user denied the dialog (or, with interaction off, a locked keychain, K3).
    package static let authFailed = KeychainStatus(-25293)
    /// `errSecUserCanceled`: the user cancelled an unlock.
    package static let userCanceled = KeychainStatus(-128)
    /// `errSecNoSuchKeychain`.
    package static let noSuchKeychain = KeychainStatus(-25294)
    /// `errSecNoDefaultKeychain`.
    package static let noDefaultKeychain = KeychainStatus(-25307)
    /// `errSecNotAvailable`.
    package static let notAvailable = KeychainStatus(-25291)

    /// The class of EI 1.6's table. `itemNotFound` is the only status that means "no item"; everything the
    /// table does not name is a transient unavailability with its code, never absence (C6, C56, C99).
    package var outcome: KeychainOutcome {
        switch code {
        case Self.success.code: .success
        case Self.itemNotFound.code: .itemNotFound
        case Self.duplicateItem.code: .duplicateItem
        case Self.interactionNotAllowed.code: .unavailable(.interactionRequired)
        case Self.authFailed.code, Self.userCanceled.code: .unavailable(.denied)
        default: .unavailable(.transient(code: code))
        }
    }

    /// The decimal status; OS codes are not secret and log `.public`.
    package var description: String { String(code) }
}

/// The class of one Keychain status (EI 1.6 OSStatus table).
package enum KeychainOutcome: Sendable, Hashable {
    /// The call did what it was asked.
    case success
    /// The keychain searched and found no item.
    case itemNotFound
    /// An add found an existing item; nothing was replaced.
    case duplicateItem
    /// The keychain could not answer now: interaction required, denied, or a transient status.
    case unavailable(Unavailability)
}

/// How long a caller waits for a Keychain answer before treating the call as pending user interaction (EI 1.6).
///
/// A deadline never cancels the call: it stays outstanding on its thread, later callers join it, and its late
/// answer is announced so that waiting accounts retry without a timer loop.
package enum KeychainDeadline: Sendable, Equatable {
    /// The agent and background paths: 2 s, then `.unavailable(.interactionRequired)`.
    case background
    /// The app's launch path: 50 ms before placeholders (backbone 6.2).
    case launch
    /// A user-initiated "Allow access" action: wait for the user's answer.
    case userInitiated

    /// The wait, or `.unbounded` for the user's own action.
    var limit: DeadlineLimit {
        switch self {
        case .background: .after(.seconds(2))
        case .launch: .after(.milliseconds(50))
        case .userInitiated: .unbounded
        }
    }
}

/// How long one wait may last.
enum DeadlineLimit: Sendable, Equatable {
    /// Until this much time has passed.
    case after(Duration)
    /// Until the call answers.
    case unbounded
}
