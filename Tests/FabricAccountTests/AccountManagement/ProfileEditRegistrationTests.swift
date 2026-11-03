import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
@testable import FabricWork
import Foundation
import Testing

/// The profile edit's agent-access registration (agent access 4.2, 6.3; CR-W12-93): every value is `profile`, an
/// agent's edit imported by the owner reads running until its intent succeeds and then the success AA 6.3 names, its
/// preview read back from the intent, and the server's 403 reads `not_permitted`.
@Suite(.scratchDirectory)
struct ProfileEditRegistrationTests {
    /// Every value of the profile edit, the display name's and another field's, sets and removals alike, is `profile`.
    @Test func everyPayloadValueDeclaresItsClass() {
        // Arrange
        let values = ProfileEditValue.allCases.map(\.command)

        // Act
        let classes = values.map(\.actionClass)

        // Assert
        #expect(classes == Array(repeating: .is(.profile), count: ProfileEditValue.allCases.count))
    }

    /// Each value, submitted by the agent and imported by the owner, reads its preview back from its intent, reads
    /// running until the intent succeeds, and then its success, compared with the literal JSON object AA 6.3 names.
    @Test(arguments: ProfileEditValue.allCases)
    func everyRegisteredValueHasStatusSuccessAndPreview(_ value: ProfileEditValue) async throws {
        // Arrange
        let rig = try await ProfileEditRig.make()
        let id = try await rig.submitAndImport(value.command)
        let preview = try await rig.read { snapshot throws(StoreFailure) in try rig.kinds.preview(of: id, in: snapshot) }
        let before = try await rig.status(of: id)

        // Act
        try await rig.end(id) { header, txn throws(StoreFailure) in try IntentWrites.succeed(header, retention: .delete, in: &txn) }
        let after = try await rig.status(of: id)

        // Assert
        #expect(preview == .preview(value.command.preview))
        #expect(before == .found(.running(.unmeasured)))
        guard case .found(.succeeded(let success)) = after else {
            Issue.record("the edit did not read succeeded: \(after)")
            return
        }
        #expect(success.kind == ProfileEditOperation.kindID.commandKind)
        #expect(success.value == value.successJSON)
    }

    /// A display-name edit the server refused with 403 reads the kind's `not_permitted`; one that gave up keeps the
    /// shared reason.
    @Test func refusedProfileEditReadsNotPermitted() async throws {
        // Arrange
        let rig = try await ProfileEditRig.make()
        let refused = try await rig.submitAndImport(ProfileEditValue.setDisplayName.command)
        let gaveUp = try await rig.submitAndImport(ProfileEditValue.setDisplayName.command)
        let forbidden = try ErrorCode("M_FORBIDDEN")

        // Act
        try await rig.end(refused) { header, txn throws(StoreFailure) in
            try IntentWrites.fail(header, reason: .rejected(forbidden), kinds: rig.intentKinds, in: &txn)
        }
        try await rig.end(gaveUp) { header, txn throws(StoreFailure) in try IntentWrites.fail(header, reason: .gaveUp, kinds: rig.intentKinds, in: &txn) }
        let statuses = [try await rig.status(of: refused), try await rig.status(of: gaveUp)]

        // Assert
        let notPermitted = AccountOperationCommand<ProfileEditOperation>.failureReasons[0]
        #expect(notPermitted.code == "not_permitted")
        #expect(statuses == [.found(.failed(.registered(notPermitted))), .found(.failed(.terminal(.gaveUp)))])
    }
}

/// One value of the profile edit.
enum ProfileEditValue: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The display name set.
    case setDisplayName
    /// The display name removed.
    case removeDisplayName
    /// Another field set.
    case setField
    /// Another field removed.
    case removeField

    /// The case's name.
    var testDescription: String { rawValue }

    /// The command.
    var command: AccountOperationCommand<ProfileEditOperation> {
        switch self {
        case .setDisplayName: AccountOperationCommand(.set(field: "displayname", value: "Alice Liddell"))
        case .removeDisplayName: AccountOperationCommand(.remove(field: "displayname"))
        case .setField: AccountOperationCommand(.set(field: "m.tz", value: "Europe/London"))
        case .removeField: AccountOperationCommand(.remove(field: "m.tz"))
        }
    }

    /// The success AA 6.3 names, written out.
    var successJSON: JSONValue {
        switch self {
        case .setDisplayName: ["display_name": "Alice Liddell"]
        case .removeDisplayName: ["display_name": nil]
        case .setField: ["field": "m.tz", "value": "Europe/London"]
        case .removeField: ["field": "m.tz", "value": nil]
        }
    }
}

/// An account store with the work module, the profile edit's kind, an inbox the agent writes and the owner's importer.
struct ProfileEditRig {
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The intent kinds.
    let intentKinds: IntentKindRegistry
    /// The registered kinds the status is read through.
    let kinds: RegisteredKinds
    /// Writes the agent's commands.
    let submitter: InboxCommandSubmitter
    /// Imports them as the owner does.
    let importer: CommandImporter
    /// The inbox.
    let inbox: InboxWriter

    /// A fresh rig.
    static func make() async throws -> ProfileEditRig {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "profile"))
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = StoreLocation(root: paths, account: account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, WorkModule.self])
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: FixedKey(), feed: ChangeFeed())
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .agent, sealing: FixedKey())
        var intentKinds = IntentKindRegistry()
        try intentKinds.register(AccountOperationKind<ProfileEditOperation>(context: try OperationKindFixture.make().context))
        var handlers = CommandHandlerRegistry()
        try handlers.register(AccountOperationHandler<ProfileEditOperation>(creator: IntentCreator(kinds: intentKinds)))
        let inbox = try await InboxWriter.open(store.paths, profile: ConnectionProfile(.app), sealing: FixedKey(), modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: account, role: .agent, signals: RecordingSignals(), localImports: ImportTrigger())
        let importer = CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: ManualTimeSource().timeSource)
        let kinds = try RegisteredKinds([KindRegistration(AccountOperationCommand<ProfileEditOperation>.self, intentKinds: [ProfileEditOperation.kindID])])
        return ProfileEditRig(writer: writer, readers: readers, intentKinds: intentKinds, kinds: kinds, submitter: submitter, importer: importer, inbox: inbox)
    }

    /// Writes `command` to the inbox as the agent's and imports it as the owner does.
    func submitAndImport(_ command: AccountOperationCommand<ProfileEditOperation>) async throws -> CommandID {
        let origin = CommandOrigin.agentAccess(
            AgentAccessOrigin(
                client: try ClientKey(bytes: Array(repeating: 2, count: 16)), tool: try CommandTag("set_display_name"),
                arguments: try ArgumentDigest(bytes: Array(repeating: 3, count: 32))))
        let submitted = try Command(command, lane: .serial(.accountSecurity), origin: origin)
        _ = try await submitter.submit(submitted)
        _ = try await importer.importPending()
        return submitted.id
    }

    /// Ends `id`'s intent with `body`, as the engine does.
    func end(_ id: CommandID, _ body: @escaping @Sendable (IntentHeader, inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context) {
            txn throws(StoreFailure) in
            guard case .found(let header) = try IntentRecords.header(of: IntentID(id), in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no intent to end"))
            }
            try body(header, &txn)
        }
    }

    /// The status of `id`, read as the agent reads it.
    func status(of id: CommandID) async throws -> OperationLookup {
        try await OperationStatusReader(kinds: kinds).status(of: id, kind: AccountOperationCommand<ProfileEditOperation>.kind, readers: readers, inbox: inbox)
    }

    /// Runs `body` on a snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }
}

extension IntentKindID {
    /// The command kind of the same name.
    var commandKind: CommandKindID {
        CommandKindID(rawValue)
    }
}
