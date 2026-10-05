package import FabricCore
internal import FabricSQLite
internal import os

/// The only mutation handle of a fenced store. Not copyable, not Sendable: it cannot escape the writer
/// (backbone 2.3).
///
/// Every write states its `StatementEffect`; the marks collect in `dirty`, which the writer hands to the
/// registered projections before `COMMIT` and publishes afterwards. While a projection runs, a mark into an
/// input of a projection at the same or an earlier stage throws `projectionOrder` before the statement runs.
package struct WriteTransaction: ~Copyable {
    /// The generation verified at BEGIN.
    package let generation: OwnershipGeneration
    /// Why this transaction runs.
    package let origin: CommitOrigin
    /// Ambient values projections may read (attention facts, the BEGIN instant, the receipt instant).
    package let context: CommitContext
    /// Inputs changed so far.
    package private(set) var dirty: DirtySet
    /// The writer connection, inside `BEGIN IMMEDIATE`.
    let connection: SQLiteConnection
    /// The store's projections.
    let registry: ProjectionRegistry
    /// The source of the sealing key.
    let sealing: any SealingKeyProvider
    /// Whether the body or a projection is running.
    private var phase: TransactionPhase = .body
    /// The marks each projection has already consumed in this transaction.
    private var projected: [ProjectionName: DirtySet] = [:]
    /// The SQLite virtual-machine steps the projections' statements ran in this transaction: the work of the
    /// projection pass, which Law 11 bounds by the change rather than by the room (DC 4.1). Tests compare it
    /// across room sizes; a whole-room read shows up as steps that grow with the room.
    package private(set) var projectionSteps: Int64 = 0

    /// A transaction on `connection`, which the writer has just begun and fence-checked.
    init(
        generation: OwnershipGeneration, origin: CommitOrigin, context: CommitContext, connection: SQLiteConnection,
        registry: ProjectionRegistry, sealing: any SealingKeyProvider
    ) {
        self.generation = generation
        self.origin = origin
        self.context = context
        self.connection = connection
        self.registry = registry
        self.sealing = sealing
        dirty = DirtySet()
    }

    /// Runs one statement of a schema module, recording the scope it changes.
    package mutating func execute<S: StoreStatement>(
        _ statement: S, _ bindings: S.Bindings, effect: StatementEffect
    ) throws(StoreFailure) {
        try checkStage(of: effect)
        try StatementRunner.run(statement, bindings, on: connection)
        record(effect)
    }

    /// Runs a query; reads see this transaction's own writes.
    package func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row] {
        try StatementRunner.rows(statement, bindings, on: connection)
    }

    /// Isolates one room's work: on a thrown failure, rolls back to the savepoint, discards the dirty marks
    /// recorded inside it, and rethrows.
    package mutating func isolated<Value>(
        _ scope: DirtyScope, _ body: (inout WriteTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Value {
        let savedDirty = dirty
        let savedProjected = projected
        try StatementRunner.script("SAVEPOINT isolated", on: connection)
        do {
            let value = try body(&self)
            try StatementRunner.script("RELEASE isolated", on: connection)
            return value
        } catch {
            dirty = savedDirty
            projected = savedProjected
            try StatementRunner.script("ROLLBACK TO isolated", on: connection)
            try StatementRunner.script("RELEASE isolated", on: connection)
            Log.store.debug("savepoint of \(scope.encoded, privacy: .private(mask: .hash)) rolled back")
            throw error
        }
    }

    /// Runs the registered projections of `stages` over the marks that pass `filter` and that they have not
    /// consumed yet in this transaction (DC 4.1: a room's projections inside its savepoint, the rest after).
    ///
    /// Within a stage every projection sees the marks as they were when the stage began, so projections of
    /// one stage never observe each other (backbone 2.3).
    package mutating func runProjections(_ stages: Set<ProjectionStage>, restrictedTo filter: ScopeFilter)
        throws(StoreFailure)
    {
        for stage in ProjectionStage.allCases where stages.contains(stage) {
            let stageMarks = dirty
            for entry in registry.entries(in: stage) {
                let pending = stageMarks.restricted(to: entry.inputs, filter)
                    .subtracting(projected[entry.name] ?? DirtySet())
                guard !pending.isEmpty else {
                    continue
                }
                phase = .projection(entry.name, entry.stage)
                let stepsBefore = connection.virtualMachineSteps
                defer { projectionSteps &+= connection.virtualMachineSteps &- stepsBefore }
                do {
                    try entry.projection.apply(pending, in: &self)
                } catch {
                    phase = .body
                    throw error
                }
                phase = .body
                projected[entry.name, default: DirtySet()].formUnion(pending)
            }
        }
    }

    /// Seals `plaintext` for one row of one sealed column (DC 2.4).
    package func seal(_ plaintext: [UInt8], column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> SealedBlob {
        try SealingCodec.seal(plaintext, column: column, rowKey: rowKey, with: sealing)
    }

    /// Opens a value sealed for this row of this column; a value moved from another row is `corruptRow`.
    package func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8] {
        try SealingCodec.unseal(blob, column: column, rowKey: rowKey, with: sealing)
    }

    /// Runs DDL or DML of a schema step (migrator only); schema steps change no projection input.
    mutating func executeSchema(_ sql: StaticString) throws(StoreFailure) {
        try StatementRunner.script(sql.description, on: connection)
    }

    /// Refuses a mark that would feed a projection which already ran or runs in the current stage.
    private func checkStage(of effect: StatementEffect) throws(StoreFailure) {
        guard case .projection(let name, let stage) = phase, case .changes(let changes) = effect else {
            return
        }
        for kind in changes.keys where registry.consumers(of: kind).contains(where: { $0.stage <= stage }) {
            Log.store.fault(
                "projection \(name.rawValue, privacy: .public) marked \(String(describing: kind), privacy: .public), an input of its own or an earlier stage"
            )
            throw .projectionOrder(name)
        }
    }

    /// Adds the effect's marks to `dirty`.
    private mutating func record(_ effect: StatementEffect) {
        guard case .changes(let changes) = effect else {
            return
        }
        dirty.formUnion(DirtySet(changes))
    }
}

/// What part of a write transaction is running.
private enum TransactionPhase {
    /// The caller's body.
    case body
    /// A projection's `apply`, with its name and stage.
    case projection(ProjectionName, ProjectionStage)
}
