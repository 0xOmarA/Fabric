import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The words the guest-removal rounds compare: outcomes and stages as the tests name them.
enum RemovalWords {
    /// A confirmation, as its case name (`oldSession` with the user that replaced the guest).
    static func describe(_ confirmation: GuestRemovalConfirmation) -> String {
        switch confirmation {
        case .unavailable: "unavailable"
        case .guest: "guest"
        case .interruptedUpgrade: "interruptedUpgrade"
        case .oldSession(let user): "oldSession \(user.rawValue)"
        case .endedGuest: "endedGuest"
        case .notAGuest: "notAGuest"
        }
    }

    /// A removal's outcome, as its case name.
    static func describe(_ outcome: GuestRemovalOutcome) -> String {
        switch outcome {
        case .removalStarted: "removalStarted"
        case .upgradeFinished: "upgradeFinished"
        case .unavailable: "unavailable"
        case .notAGuest: "notAGuest"
        case .failed: "failed"
        case .conversationsUnreadable: "conversationsUnreadable"
        }
    }

    /// An upgrade attempt's outcome, as its case name.
    static func describe(_ outcome: GuestUpgradeOutcome) -> String {
        switch outcome {
        case .upgraded: "upgraded"
        case .upgradedOnNewDevice: "upgradedOnNewDevice"
        case .separateAccount: "separateAccount"
        case .notOffered: "notOffered"
        case .notUpgraded: "notUpgraded"
        case .continuityFailed: "continuityFailed"
        case .failed: "failed"
        }
    }

    /// A stage, as the tests name it.
    static func describe(_ stage: AccountStage) -> String {
        switch stage {
        case .creating: "creating"
        case .active: "active"
        case .softLoggedOut(.upgradeInterrupted): "softLoggedOut(upgradeInterrupted)"
        case .retired(.replacedAtUpgrade): "retired(replacedAtUpgrade)"
        case .retired(.storeMissing): "retired(storeMissing)"
        case .retired(.deviceRevoked(let evidence)): "retired(deviceRevoked(\(evidence)))"
        case .loggingOut(let step): "loggingOut(\(step))"
        case .softLoggedOut, .retired, .unknown: "\(stage)"
        }
    }

    /// The requests among `exchanges` that end with `suffix`, sent as `POST`.
    static func posts(endingWith suffix: String, in exchanges: [ServerExchange]) -> Int {
        exchanges.filter { $0.request.method == .post && $0.request.path.hasSuffix(suffix) }.count
    }
}

/// An in-place upgrade held at its answer, the removal tried meanwhile, the answer lost, and the removal after it.
struct InterruptedRemovalRound: Sendable {
    /// The confirmation and the removal while the attempt ran.
    let whileAttempting: [String]
    /// The attempt's outcome.
    let attempt: String
    /// The guest's upgrade journal after the attempt: `requested`, another step, or `none`.
    let journal: String
    /// The guest's stage after the attempt, `gone` without a row.
    let stageAfterAttempt: String
    /// Every stage the registry committed for the guest before the removal, in commit order.
    let stagesBeforeRemoval: [String]
    /// The confirmation after the attempt.
    let confirmation: String
    /// The removal's outcome after the attempt.
    let removal: String
    /// Whether the guest's account folder exists once the removal settled.
    let folderAtEnd: Bool
    /// Whether the guest's row exists once the removal settled.
    let rowAtEnd: Bool
    /// `/leave` requests in all.
    let leaves: Int
    /// `/logout` requests in all.
    let logouts: Int
    /// The user's membership in the two rooms at the server.
    let memberships: [String?]
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// The guest joins two of Bob's rooms, starts the upgrade, which the server holds, and is removed around its loss;
    /// the attempt's `whoami` after the lost answer is answered 500 once, a transient failure that resolves nothing.
    static func run(guest: GuestSeed, bob: InProcessPeer, on mac: LifecycleMac) async throws -> InterruptedRemovalRound {
        let ran = try await mac.incarnation { life -> InterruptedReading in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            var rooms: [RoomId] = []
            for _ in 0..<2 {
                rooms.append(try await bob.createRoom(inviting: [guest.model.userId], encrypted: false))
            }
            try await app.settle()
            for room in rooms {
                try await RemovalRound.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), as: guest.key, in: app)
                try await app.settle()
            }
            let removal = app.runtime.guestRemoval()
            let upgrade = app.upgrade
            let consent = DestructiveConsent(confirming: .account(guest.key))
            let attempt = mac.time.activity.root("test.upgrade") {
                await upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
            }
            try await app.settle()
            let whileAttempting = [
                RemovalWords.describe(await removal.confirmation(of: guest.key)),
                RemovalWords.describe(await removal.remove(guest.key, consent: consent, leaveConversations: true)),
            ]
            mac.server.enqueue(
                .response(.matrixError(status: 500, errcode: "M_UNKNOWN", message: "transient")),
                for: RequestPattern(.get, "/_matrix/client/v3/account/whoami"))
            mac.server.update { context in
                for parked in context.parked where parked.request.method == .post && parked.request.path == "/_matrix/client/v3/register" {
                    context.answer(parked.exchange, with: .fault(.connectionLost))
                }
            }
            try await app.settle()
            let outcome = await attempt.value
            let journal: String
            switch try await GuestStoreReads(paths: mac.paths, profile: .host).journal(of: guest.key) {
            case .none: journal = "none"
            case .found(.requested): journal = "requested"
            case .found(let step): journal = "\(step)"
            }
            let stageAfterAttempt: String
            switch try await app.registry.account(guest.key) {
            case .found(let row): stageAfterAttempt = RemovalWords.describe(row.stage)
            case .confirmedAbsent: stageAfterAttempt = "gone"
            }
            let stagesBeforeRemoval = mac.ledger.stages(of: guest.key).map(RemovalWords.describe)
            let confirmation = RemovalWords.describe(await removal.confirmation(of: guest.key))
            let removed = RemovalWords.describe(await removal.remove(guest.key, consent: consent, leaveConversations: true))
            try await app.settle {
                guard case .found = try await app.registry.account(guest.key) else {
                    return true
                }
                return false
            }
            return InterruptedReading(
                rooms: rooms, whileAttempting: whileAttempting, attempt: RemovalWords.describe(outcome), journal: journal,
                stageAfterAttempt: stageAfterAttempt, stagesBeforeRemoval: stagesBeforeRemoval, confirmation: confirmation, removal: removed, rowAtEnd: try await app.registry.account(guest.key) != .confirmedAbsent)
        }
        let reading = try ran.outcome.get()
        let exchanges = mac.server.exchanges
        return InterruptedRemovalRound(
            whileAttempting: reading.whileAttempting, attempt: reading.attempt, journal: reading.journal,
            stageAfterAttempt: reading.stageAfterAttempt, stagesBeforeRemoval: reading.stagesBeforeRemoval, confirmation: reading.confirmation,
            removal: reading.removal, folderAtEnd: FilePresenceProbe.exists(StoreLocation(root: mac.paths, account: guest.key).paths.directory),
            rowAtEnd: reading.rowAtEnd, leaves: RemovalWords.posts(endingWith: "/leave", in: exchanges),
            logouts: RemovalWords.posts(endingWith: "/_matrix/client/v3/logout", in: exchanges),
            memberships: reading.rooms.map { mac.model.membership(of: guest.model.userId, in: $0) }, ledgerViolations: mac.ledger.violations)
    }
}

/// What the interrupted round read inside its incarnation.
private struct InterruptedReading: Sendable {
    /// Bob's rooms the guest joined.
    let rooms: [RoomId]
    /// The confirmation and removal while the attempt ran.
    let whileAttempting: [String]
    /// The attempt's outcome.
    let attempt: String
    /// The journal after it.
    let journal: String
    /// The guest's stage after it.
    let stageAfterAttempt: String
    /// The guest's committed stages before the removal.
    let stagesBeforeRemoval: [String]
    /// The confirmation after it.
    let confirmation: String
    /// The removal after it.
    let removal: String
    /// Whether the row exists at the end.
    let rowAtEnd: Bool
}

/// Where a killed upgrade onto another device stops before the guest's removal from a held launch.
enum HalfUpgradeRemoval: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Killed after the new device's creation transaction: the removal finishes the new device.
    case finishing
    /// Killed after the new device's binding: the removal undoes it and removes the guest.
    case undoing
    /// Killed after the creation transaction, the new store unreadable: the new row waits and the guest is removed.
    case unreadable

    /// The point the upgrade dies at.
    var killPoint: String {
        switch self {
        case .finishing, .unreadable: "creation.afterCreationTransaction"
        case .undoing: "creation.afterBinding"
        }
    }

    /// The removal's outcome.
    var expectedRemoval: String {
        switch self {
        case .finishing: "upgradeFinished"
        case .undoing, .unreadable: "removalStarted"
        }
    }

    /// The new device's stage right after the removal; `gone` without a row.
    var expectedNewWhileHeld: String {
        switch self {
        case .finishing: "active"
        case .undoing: "gone"
        case .unreadable: "creating"
        }
    }

    /// The guest's stage right after the removal.
    var expectedGuestWhileHeld: String {
        switch self {
        case .finishing: "retired(replacedAtUpgrade)"
        case .undoing, .unreadable: "loggingOut(stoppingOwners)"
        }
    }

    /// What of the new device (row, Keychain item, files) exists right after the removal.
    var expectedNewLeftovers: [String] {
        switch self {
        case .finishing, .unreadable: ["row", "item", "files"]
        case .undoing: []
        }
    }

    /// Whether the guest's files stay: only a finished upgrade keeps them, as a retired store.
    var guestFilesKept: Bool {
        self == .finishing
    }

    /// The rows once the next launch settled, as `guest <stage>` and `new <stage>`.
    var expectedAtEnd: [String] {
        switch self {
        case .finishing: ["guest retired(replacedAtUpgrade)", "new active"]
        case .undoing: []
        case .unreadable: ["new active"]
        }
    }

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

/// A killed upgrade onto another device, the guest's removal from a held launch, and the next launch.
struct HalfUpgradeRemovalRound: Sendable {
    /// Where the app died.
    let killedAt: String?
    /// The removal's outcome.
    let removal: String
    /// The new device's stage right after the removal; `gone` without a row.
    let newWhileHeld: String
    /// The guest's stage right after the removal; `gone` without a row.
    let guestWhileHeld: String
    /// What of the new device exists right after the removal: `row`, `item`, `files`.
    let newLeftovers: [String]
    /// Whether the guest's folder exists once the next launch settled.
    let guestFolderAtEnd: Bool
    /// Whether the new store's files are byte for byte as the kill left them, or gone where the removal undid them.
    let newFilesUnchanged: Bool
    /// The leaves the registry owes for the guest right after the removal.
    let owedLeaves: [RoomId]
    /// The rows once the next launch settled, as `guest <stage>` and `new <stage>`.
    let atEnd: [String]
    /// Whether any commit showed the guest `loggingOut`.
    let guestEverLoggingOut: Bool
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// Kills the upgrade at `removal`'s point, removes the guest from a held launch, then launches the app.
    static func run(_ removal: HalfUpgradeRemoval, guest: GuestSeed, on mac: LifecycleMac) async throws -> HalfUpgradeRemovalRound {
        let rule = CrashScopeRule(name: removal.killPoint, match: .occurrence(1), action: .halt)
        let killed = try await mac.incarnation(rules: [rule]) { life in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            _ = await app.upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
            try? await app.settle { !life.isAlive }
        }
        _ = try killed.outcome.get()
        let killedAt: String? =
            switch killed.end {
            case .survived: nil
            case .killed(let boundary): boundary.point.name
            }
        guard let new = mac.ledger.created.first(where: { $0 != guest.key }) else {
            throw LifecycleFailure.unexpected("the upgrade made no new row")
        }
        let newStore = StoreLocation(root: mac.paths, account: new).paths
        let filesBefore = try StoreFiles.read(newStore.directory)
        if removal == .unreadable {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: newStore.store.path(percentEncoded: false))
        }
        let held = try await mac.incarnation { life -> HeldRemovalReading in
            let parts = try await life.heldApp()
            let runtime = try ProcessRuntime(environment: parts.environment, agentStatus: .none, logouts: parts.logouts)
            let outcome = await runtime.guestRemoval().remove(guest.key, consent: DestructiveConsent(confirming: .account(guest.key)), leaveConversations: true)
            let registry = parts.environment.registry
            let rows = try await registry.accounts()
            var leftovers: [String] = []
            if rows.contains(where: { $0.key == new }) {
                leftovers.append("row")
            }
            if mac.keychain.value(of: MemoryKeychainItem(mac.namespace.sealingKeyItem(new))) != nil {
                leftovers.append("item")
            }
            if FilePresenceProbe.exists(newStore.directory) {
                leftovers.append("files")
            }
            return HeldRemovalReading(
                removal: RemovalWords.describe(outcome), new: rows.first { $0.key == new }.map { RemovalWords.describe($0.stage) } ?? "gone",
                guest: rows.first { $0.key == guest.key }.map { RemovalWords.describe($0.stage) } ?? "gone", leftovers: leftovers,
                owed: rows.contains { $0.key == guest.key } ? try await registry.pendingGuestLeaves(guest.key) : [])
        }
        if removal == .unreadable {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: newStore.store.path(percentEncoded: false))
        }
        let reading = try held.outcome.get()
        let unchanged = FilePresenceProbe.exists(newStore.directory) ? try StoreFiles.read(newStore.directory) == filesBefore : !reading.leftovers.contains("files")
        let next = try await mac.incarnation { life -> [String] in
            let app = try await life.launch(.app)
            try await app.settle {
                guard case .found(let row) = try await app.registry.account(guest.key) else {
                    return true
                }
                if case .loggingOut = row.stage {
                    return false
                }
                return true
            }
            let rows = try await app.registry.accounts()
            return rows.filter { $0.key == guest.key }.map { "guest \(RemovalWords.describe($0.stage))" }
                + rows.filter { $0.key == new }.map { "new \(RemovalWords.describe($0.stage))" }
        }
        let atEnd = try next.outcome.get()
        return HalfUpgradeRemovalRound(
            killedAt: killedAt, removal: reading.removal, newWhileHeld: reading.new, guestWhileHeld: reading.guest, newLeftovers: reading.leftovers,
            guestFolderAtEnd: FilePresenceProbe.exists(StoreLocation(root: mac.paths, account: guest.key).paths.directory),
            newFilesUnchanged: unchanged, owedLeaves: reading.owed, atEnd: atEnd,
            guestEverLoggingOut: mac.ledger.stages(of: guest.key).contains { if case .loggingOut = $0 { true } else { false } },
            ledgerViolations: mac.ledger.violations)
    }
}

/// What a held launch's removal left.
private struct HeldRemovalReading: Sendable {
    /// The removal's outcome.
    let removal: String
    /// The new device's stage, or `gone`.
    let new: String
    /// The guest's stage, or `gone`.
    let guest: String
    /// What of the new device exists.
    let leftovers: [String]
    /// The leaves owed for the guest.
    let owed: [RoomId]
}

/// A completed upgrade onto another device and the removal of the old guest session.
struct OldSessionRemovalRound: Sendable {
    /// The attempt's outcome.
    let upgrade: String
    /// The old session's confirmation.
    let confirmation: String
    /// Its removal's outcome.
    let removal: String
    /// The new account's row before the removal, as `key stage`.
    let newBefore: String
    /// The new account's row once the removal settled.
    let newAfter: String
    /// Whether the old guest row exists once the removal settled.
    let guestRowAtEnd: Bool
    /// `/leave` requests in all.
    let leaves: Int
    /// `/logout` requests in all.
    let logouts: Int
    /// The user's membership in Bob's room at the server.
    let membership: String?
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// The guest joins Bob's room, upgrades onto another device, and its old session is removed.
    static func run(guest: GuestSeed, bob: InProcessPeer, on mac: LifecycleMac) async throws -> OldSessionRemovalRound {
        let ran = try await mac.incarnation { life -> OldSessionReading in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            let room = try await bob.createRoom(inviting: [guest.model.userId], encrypted: false)
            try await app.settle()
            try await RemovalRound.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), as: guest.key, in: app)
            try await app.settle()
            let outcome = await app.upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
            try await app.settle()
            let row = { () async throws -> String in
                guard let new = try await app.registry.accounts().first(where: { $0.replaces == .replacing(guest.key) }) else {
                    return "none"
                }
                return "\(new.key.rawValue) \(RemovalWords.describe(new.stage))"
            }
            let before = try await row()
            let removal = app.runtime.guestRemoval()
            let confirmation = RemovalWords.describe(await removal.confirmation(of: guest.key))
            let removed = RemovalWords.describe(
                await removal.remove(guest.key, consent: DestructiveConsent(confirming: .account(guest.key)), leaveConversations: true))
            try await app.settle {
                guard case .found = try await app.registry.account(guest.key) else {
                    return true
                }
                return false
            }
            return OldSessionReading(
                room: room, upgrade: RemovalWords.describe(outcome), confirmation: confirmation, removal: removed, before: before, after: try await row(),
                guestRow: try await app.registry.account(guest.key) != .confirmedAbsent)
        }
        let reading = try ran.outcome.get()
        let exchanges = mac.server.exchanges
        return OldSessionRemovalRound(
            upgrade: reading.upgrade, confirmation: reading.confirmation, removal: reading.removal, newBefore: reading.before, newAfter: reading.after,
            guestRowAtEnd: reading.guestRow, leaves: RemovalWords.posts(endingWith: "/leave", in: exchanges),
            logouts: RemovalWords.posts(endingWith: "/_matrix/client/v3/logout", in: exchanges),
            membership: mac.model.membership(of: guest.model.userId, in: reading.room), ledgerViolations: mac.ledger.violations)
    }
}

/// What the old-session round read inside its incarnation.
private struct OldSessionReading: Sendable {
    /// Bob's room.
    let room: RoomId
    /// The attempt's outcome.
    let upgrade: String
    /// The confirmation.
    let confirmation: String
    /// The removal.
    let removal: String
    /// The new row before.
    let before: String
    /// The new row after.
    let after: String
    /// Whether the guest row exists at the end.
    let guestRow: Bool
}

/// How a guest's token is rejected while its upgrade's exchange is held (EI 1.10 step 5, 1.36).
enum HeldTokenRejection: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The server performs an in-place upgrade, refuses the old token from the stage answer on, and holds the answer.
    case revokedBeforeAnswer
    /// The guest's next `/sync` is answered once with a soft logout; the held registration is then refused before any
    /// stage.
    case softLogoutOnce
    /// The guest's token is revoked for every request; the held registration is then refused before any stage.
    case revokedForGood

    /// How the server answers the upgrade.
    var serverAnswer: FabricTestServer.GuestUpgrade {
        switch self {
        case .revokedBeforeAnswer: .inPlace(.revokedBeforeAnswer)
        case .softLogoutOnce, .revokedForGood: .inPlace(.kept)
        }
    }

    /// The attempt's outcome.
    var expectedOutcome: String {
        switch self {
        case .revokedBeforeAnswer: "upgraded"
        case .softLogoutOnce, .revokedForGood: "notOffered"
        }
    }

    /// The guest's row once everything settled, as `stage access`.
    var expectedEnd: String {
        switch self {
        case .revokedBeforeAnswer: "active member"
        case .softLogoutOnce: "active guest"
        case .revokedForGood: "retired(deviceRevoked(hardLogout)) guest"
        }
    }

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

/// A guest's upgrade whose exchange the server holds while the guest's token is rejected, and how it ends.
struct TokenRejectionRound: Sendable {
    /// The guest's stage once settled while the exchange was held, read twice (a second settle changes nothing).
    let whileHeld: [String]
    /// The attempt's outcome.
    let outcome: String
    /// The guest's row once everything settled, as `stage access`.
    let end: String
    /// Whether the row kept the guest's device.
    let sameDevice: Bool
    /// The stages the ledger showed for the guest before the exchange was answered.
    let stagesWhileHeld: [String]
    /// Requests of the guest's first token still parked at the server at the end.
    let oldTokenParked: Int
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// Runs `rejection` against `guest`, who joined Bob's room so a message of Bob's ends its long poll.
    static func run(_ rejection: HeldTokenRejection, guest: GuestSeed, bob: InProcessPeer, on mac: LifecycleMac) async throws -> TokenRejectionRound {
        let ran = try await mac.incarnation { life -> TokenRejectionRound in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            let room = try await bob.createRoom(inviting: [guest.model.userId], encrypted: false)
            try await app.settle()
            try await RemovalRound.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), as: guest.key, in: app)
            try await app.settle()
            if rejection != .revokedBeforeAnswer {
                mac.holdNextRegistration()
            }
            let upgrade = app.upgrade
            let attempt = mac.time.activity.root("test.upgrade") {
                await upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
            }
            try await app.settle()
            switch rejection {
            case .revokedBeforeAnswer:
                break
            case .softLogoutOnce:
                mac.server.enqueue(
                    .response(.json(status: 401, ["errcode": "M_UNKNOWN_TOKEN", "error": "soft", "soft_logout": true])),
                    for: RequestPattern(.get, "/_matrix/client/v3/sync"))
            case .revokedForGood:
                _ = try mac.model.signInAgain(guest.model)
            }
            _ = try await bob.send(text: "wake", in: room)
            let interrupted = AccountStage.softLoggedOut(.upgradeInterrupted)
            try await app.settle { try await Self.stage(of: guest, in: app) == interrupted }
            let first = try await Self.stage(of: guest, in: app).map(RemovalWords.describe) ?? "gone"
            try await app.settle()
            let second = try await Self.stage(of: guest, in: app).map(RemovalWords.describe) ?? "gone"
            let stagesWhileHeld = mac.ledger.stages(of: guest.key).map(RemovalWords.describe)
            switch rejection {
            case .revokedBeforeAnswer:
                mac.model.releaseHeldUpgrade()
            case .softLogoutOnce, .revokedForGood:
                mac.answerHeldRegistration(with: .response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "no upgrade")))
            }
            try await app.settle()
            let outcome = RemovalWords.describe(await attempt.value)
            try await app.settle { try await Self.stage(of: guest, in: app) != interrupted }
            guard case .found(let row) = try await app.registry.account(guest.key) else {
                throw LifecycleFailure.noRow(guest.key)
            }
            return TokenRejectionRound(
                whileHeld: [first, second], outcome: outcome, end: "\(RemovalWords.describe(row.stage)) \(row.access)",
                sameDevice: row.deviceId == guest.model.deviceId, stagesWhileHeld: stagesWhileHeld,
                oldTokenParked: mac.parkedRequests(presenting: guest.model.accessToken), ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }

    /// The guest's stage now.
    private static func stage(of guest: GuestSeed, in app: LifecycleProcess) async throws -> AccountStage? {
        guard case .found(let row) = try await app.registry.account(guest.key) else {
            return nil
        }
        return row.stage
    }
}
