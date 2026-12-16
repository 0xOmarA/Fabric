import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Testing

/// Registries of another release built from this build's (CR-W10-3-1): a later release's composition that writes a
/// kind at a newer payload version or knows a command kind this build does not, which BB-A30's system test runs
/// against an unchanged host.
@Suite(.scratchDirectory) struct RegistryVariantTests {
    /// A kind redeclared with versions 1 to 2 writes its rows at version 2 and decodes that version with the kind's
    /// own decoder, while the registry it came from refuses version 2.
    @Test func redeclaredKindWritesItsNewCurrentVersionWhichTheDeclaredBuildRefuses() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let owner = try await fixture.owner()
        let declared = try TestRegistry.kinds(server: FakeServer())
        let later = try declared.redeclaring(SendKind.id, versions: DeclaredPayloadVersions(oldestReadable: 1, current: 2))
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "later", txnId: .generate()))
        let creator = IntentCreator(kinds: later)
        let json = #"{"room":"!r:example.org","body":"hi","txnId":"fabAAAAAAAAAAAAAAAAAAAAAA","frozen":"hi"}"#

        // Act
        _ = try await owner.write { txn throws(StoreFailure) in try creator.insert(send, in: &txn) }
        let header = try await owner.header(send.id)
        let byLater = later.decodeFixture(kind: SendKind.id, version: try PayloadVersion(2), payload: Array(json.utf8))
        let byDeclared = declared.decodeFixture(kind: SendKind.id, version: try PayloadVersion(2), payload: Array(json.utf8))

        // Assert
        guard case .found(let row) = header else {
            Issue.record("the redeclared kind's intent was not written: \(header)")
            return
        }
        #expect(row.payloadVersion.value == 2)
        guard case .decoded(let payload) = byLater else {
            Issue.record("the redeclared registry did not decode version 2: \(byLater)")
            return
        }
        #expect((payload as? SendPayload)?.body == "hi")
        guard case .unknownVersion = byDeclared else {
            Issue.record("the declared registry decoded version 2: \(byDeclared)")
            return
        }
    }

    /// Redeclaring a kind the registry does not hold, or with versions out of order, is refused.
    @Test func redeclaringAnUnknownKindOrAnInvalidRangeIsRefused() throws {
        // Arrange
        let declared = try TestRegistry.kinds(server: FakeServer())
        let unknown = IntentKindID("test.unknown")
        let reversed = DeclaredPayloadVersions(oldestReadable: 2, current: 1)

        // Act
        let unknownResult = Result { () throws(RegistryVariantError) in try declared.redeclaring(unknown, versions: .firstOnly) }
        let reversedResult = Result { () throws(RegistryVariantError) in try declared.redeclaring(SendKind.id, versions: reversed) }

        // Assert
        #expect(unknownResult.failure == .intentKindNotRegistered(unknown))
        #expect(reversedResult.failure == .invalidPayloadVersions(SendKind.id, .oldestAfterCurrent(reversed)))
    }

    /// A row of an aliased command kind waits in the inbox for the registry without the alias and is imported by
    /// the aliased kind's handler, as one intent with the command's ID, by the registry with it.
    @Test func aliasedCommandKindIsImportedByTheHandlerItAliases() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let room = try TestRooms.r()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let alias = CommandKindID("test.laterSend")
        let send = SendCommand(room: room, body: "later kind", txnId: .generate())
        let command = Command(
            id: CommandID.random(), kind: alias, payloadVersion: try PayloadVersion(1), lane: .serial(.room(room)), origin: .ui,
            payload: send.jsonValue(), trace: TraceID.random())
        let owner = try await fixture.owner()
        let kinds = try TestRegistry.kinds(server: FakeServer())
        let handlers = try TestRegistry.handlers(kinds: kinds)
        let without = CommandImporter(inbox: inbox, writer: owner.writer, handlers: handlers, time: ManualTimeSource().timeSource)
        let with = CommandImporter(inbox: inbox, writer: owner.writer, handlers: try handlers.aliasing(SendCommand.kind, as: alias), time: ManualTimeSource().timeSource)
        _ = try await submitter.submit(command)

        // Act
        let withoutReport = try await without.importPending()
        let intentsWithout = try await owner.allIntents().map(\.id)
        let withReport = try await with.importPending()
        let intentsWith = try await owner.allIntents().map(\.id)

        // Assert
        #expect(withoutReport.waiting == [command.id])
        #expect(intentsWithout.isEmpty)
        #expect(withReport.imported == [command.id])
        #expect(intentsWith == [IntentID(command.id)])
    }

    /// Aliasing a kind without a handler, or onto a kind that has one, is refused.
    @Test func aliasingAnUnknownKindOrOntoAKnownKindIsRefused() throws {
        // Arrange
        let handlers = try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer()))
        let unknown = CommandKindID("test.unknown")

        // Act
        let unknownResult = Result { () throws(RegistryVariantError) in try handlers.aliasing(unknown, as: CommandKindID("test.other")) }
        let takenResult = Result { () throws(RegistryVariantError) in try handlers.aliasing(SendCommand.kind, as: CreateRoomCommand.kind) }

        // Assert
        #expect(unknownResult.failure == .commandKindNotRegistered(unknown))
        #expect(takenResult.failure == .commandKindTaken(CreateRoomCommand.kind))
    }
}

extension Result {
    /// The error of a failure, `nil` for a success.
    fileprivate var failure: Failure? {
        guard case .failure(let error) = self else {
            return nil
        }
        return error
    }
}
