package import FabricCore
internal import Foundation

/// Acquires leases; blocking waits run on a dedicated thread, never the cooperative pool (backbone 3.2).
package protocol LeaseAcquirer: Sendable {
    /// Waits for the lock, then bumps the generation in a power-safe transaction.
    func acquire(_ store: StoreLocation, as role: ProcessRole, wait: LockWait)
        async throws(OwnershipFailure) -> OwnershipLease
}

/// How long to wait for the kernel lock.
package enum LockWait: Sendable, Equatable {
    /// Fail at once if held.
    case immediate
    /// Block until released.
    case untilReleased
}

/// Why a lease could not be acquired.
package enum OwnershipFailure: Error, Sendable, Equatable {
    /// Another process holds the lock.
    case heldBy(HolderRecord)
    /// The store's schema is newer than this build; never written.
    case schemaTooNew(SchemaVersion)
    /// The store is not initialised (agent only).
    case storeNotInitialized
    /// The account directory is not at its path (the logout journal's wipe moved it away, EI 1.11); nothing was
    /// created, held or written.
    case accountDirectoryMissing
    /// The store could not be opened.
    case store(StoreFailure)
}

/// What the lock file says about the process holding it (backbone 3.1): for diagnostics and the app's
/// escalation, which confirms the pid before it signals anything (backbone 3.3).
package enum HolderRecord: Sendable, Equatable {
    /// The holder wrote its record.
    case recorded(HolderIdentity)
    /// The file holds no readable record (the holder has not written it yet, or wrote another format).
    case unreadable
}

/// The identity a lock holder writes into the lock file.
package struct HolderIdentity: Sendable, Equatable {
    /// The holder's process ID.
    package let pid: Int32
    /// The holder's role.
    package let role: ProcessRole
    /// The holder's build.
    package let build: BuildNumber
    /// The holder's instance, which tells two runs that reused a pid apart.
    package let instance: ProcessInstanceID

    /// An identity from its parts.
    package init(pid: Int32, role: ProcessRole, build: BuildNumber, instance: ProcessInstanceID) {
        self.pid = pid
        self.role = role
        self.build = build
        self.instance = instance
    }

    /// The one-line text written into the lock file.
    var encoded: String {
        "fabric-holder 1 pid=\(pid) role=\(role.rawValue) build=\(build.value) instance=\(HexText.encode(instance.bytes))\n"
    }

    /// Parses the lock file's text; anything else is `nil`, reported as `HolderRecord.unreadable`.
    init?(encoded text: String) {
        let fields = text.split(separator: " ").map { $0.trimmingCharacters(in: .newlines) }
        guard fields.count == 6, fields[0] == "fabric-holder", fields[1] == "1" else {
            return nil
        }
        let values = Dictionary(
            fields.dropFirst(2).compactMap { field -> (String, String)? in
                let parts = field.split(separator: "=", maxSplits: 1).map(String.init)
                return parts.count == 2 ? (parts[0], parts[1]) : nil
            }, uniquingKeysWith: { first, _ in first })
        guard let pid = values["pid"].flatMap({ Int32($0) }),
            let role = values["role"].flatMap(ProcessRole.init(rawValue:)),
            let buildValue = values["build"].flatMap({ Int64($0) }),
            let build = try? BuildNumber(buildValue),
            let instance = values["instance"].flatMap(ProcessInstanceID.init(hex:))
        else {
            return nil
        }
        self.init(pid: pid, role: role, build: build, instance: instance)
    }
}

/// Sixteen random bytes naming one run of a process.
package struct ProcessInstanceID: Sendable, Hashable {
    /// The bytes.
    package let bytes: [UInt8]

    /// The instance of this process, drawn once at first use: the instance of `ProcessIdentity.current`.
    package static let current = ProcessInstanceID(bytes: RandomBytes.sixteen())

    /// A new instance, for a run that is not this process's own: each member of an in-process rig of test hosts is a
    /// run of its own, so lock holder records tell the members apart as they tell processes apart.
    package static func drawn() -> ProcessInstanceID {
        ProcessInstanceID(bytes: RandomBytes.sixteen())
    }

    /// Wraps sixteen bytes.
    private init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// Parses 32 lower-case hex digits.
    init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.count == 32 else {
            return nil
        }
        let bytes = stride(from: 0, to: 32, by: 2).compactMap { offset in
            UInt8(String(decoding: digits[offset..<offset + 2], as: UTF8.self), radix: 16)
        }
        guard bytes.count == 16 else {
            return nil
        }
        self.bytes = bytes
    }
}
