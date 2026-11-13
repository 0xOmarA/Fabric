import FabricCore
@testable import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The to-device messages one verification step sends reach the server in the order the step lists them (EI 1.24): a
/// matrix-rust-sdk device (Element) drops a `done` that comes before the message it follows, and ignores a secret request
/// from a device it has not finished verifying, and then times the flow out. Each message waits for the attempt of the
/// one before it (`mustAttemptFirst`), and the secret requests wait for the `done`. Weaker oracle: the queued intents and
/// their dependencies in the store, not the order a server saw.
@Suite(.scratchDirectory)
struct VerificationSendOrderTests {
    /// A new device scans its trusted device's code: the step queues `reciprocate`, then `done`, then a request per secret.
    /// `done` waits for `reciprocate`, and every secret request waits for `done`.
    @Test func aStepsMessagesWaitForTheOneBefore() async throws {
        // Arrange
        let device = try await SelfVerifyingDevice.make()

        // Act
        _ = try await device.verifyByScanningTheTrustedDevicesCode()
        let queued = try await device.core.read { snapshot throws(StoreFailure) -> [QueuedMessage] in
            try snapshot.query(SendIntents.all, SendToDeviceKind.id.rawValue).map { row throws(StoreFailure) in
                guard case .found(let payload) = try IntentRecords.payload(of: row.id, as: SendToDeviceKind.self, in: snapshot),
                    case .plaintext(let type, _) = payload.message
                else {
                    return QueuedMessage(id: row.id, type: "", after: [])
                }
                let after = try snapshot.query(SendDependencies.of, row.id.bytes).filter { $0.kind == 2 }.map(\.target)
                return QueuedMessage(id: row.id, type: type.rawValue, after: after)
            }
        }

        // Assert
        let reciprocate = try #require(queued.first { $0.type == "m.key.verification.start" })
        let done = try #require(queued.first { $0.type == "m.key.verification.done" })
        let secrets = queued.filter { $0.type == "m.secret.request" }
        #expect(done.after == [reciprocate.id])
        #expect(!secrets.isEmpty)
        #expect(secrets.allSatisfy { $0.after == [done.id] })
    }
}

/// One queued plaintext to-device message: its intent, its event type and the intents it waits for the attempt of.
private struct QueuedMessage: Sendable {
    /// The intent.
    let id: IntentID
    /// The event type.
    let type: String
    /// The intents whose attempt it waits for.
    let after: [IntentID]
}

/// The intents of one kind, in creation order.
private enum SendIntents: StoreQuery {
    /// Every one.
    case all

    /// The kind's ID.
    typealias Bindings = String
    /// One ID.
    typealias Row = SendIntentRow

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ? ORDER BY created_commit, rowid" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One intent ID.
private struct SendIntentRow: Sendable, SQLRowDecodable {
    /// The ID.
    let id: IntentID

    /// Decodes `intent_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            id = try IntentID(bytes: try row.blob(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

/// An intent's dependencies.
private enum SendDependencies: StoreQuery {
    /// Of one intent.
    case of

    /// The intent.
    typealias Bindings = [UInt8]
    /// One dependency.
    typealias Row = SendDependencyRow

    /// The SQL: `kind` 1 mustSucceedFirst, 2 mustAttemptFirst.
    var sql: StaticString { "SELECT depends_on, kind FROM intent_dependency WHERE intent_id = ? ORDER BY depends_on" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One dependency row.
private struct SendDependencyRow: Sendable, SQLRowDecodable {
    /// The intent waited for.
    let target: IntentID
    /// Its kind code.
    let kind: Int64

    /// Decodes `depends_on, kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            target = try IntentID(bytes: try row.blob(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        kind = try row.int64(1)
    }
}
