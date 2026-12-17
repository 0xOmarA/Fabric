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
    /// All local projections run together, so each room needs just one batch of unprocessed marks.
    private var pending: [ScopeRoom: DirtySet] = [:]
    private var journal: SavepointJournal
    private var ranLocalProjections = false
    /// The SQLite virtual-machine steps the projections' statements ran in this transaction: the work of the
    /// projection pass, which Law 11 bounds by the change rather than by the room (DC 4.1). Tests compare it
    /// across room sizes; a whole-room read shows up as steps that grow with the room.
    package private(set) var projectionSteps: Int64 = 0
    /// `projectionSteps` by projection, so a test can tell which projection's work grows with the room.
    package private(set) var projectionStepsByName: [ProjectionName: Int64] = [:]
    /// The statements the writer connection has compiled since it opened (`WorkReading.preparedStatements`): a
    /// statement served from the connection's cache adds none, so tests show that the commit pipeline's own
    /// statements (the fence check, the commit counter) are prepared once per writer, never per write. It decides
    /// nothing.
    package var connectionPreparedStatements: Int64 {
        connection.preparedStatements
    }
    /// The statement runs the writer connection has started since it opened (`WorkReading.executedStatements`), so
    /// tests count the statements between two points of the pipeline. It decides nothing.
    package var connectionExecutedStatements: Int64 {
        connection.executedStatements
    }
    /// The connection's step count when the transaction began, from which `statementSteps` counts.
    private let stepsAtBegin: Int64
    /// The SQLite virtual-machine steps every statement of this transaction ran so far, the body's and the
    /// projections' alike: the work of a whole chunk, which Law 11 bounds by the chunk rather than by the room or
    /// the store. Tests compare it across room sizes (DC 16's compaction chunks); it decides nothing.
    package var statementSteps: Int64 {
        connection.virtualMachineSteps &- stepsAtBegin
    }

    /// A transaction on `connection`, which the writer has just begun and fence-checked.
    init(
        generation: OwnershipGeneration, origin: CommitOrigin, context: CommitContext, connection: SQLiteConnection,
        registry: ProjectionRegistry, sealing: any SealingKeyProvider
    ) {
        self.generation = generation
        self.origin = origin
        self.context = context
        self.connection = connection
        stepsAtBegin = connection.virtualMachineSteps
        self.registry = registry
        self.sealing = sealing
        dirty = DirtySet()
        journal = SavepointJournal()
    }

    /// Runs one statement of a schema module, recording the scope it changes.
    package mutating func execute<S: StoreStatement>(
        _ statement: S, _ bindings: S.Bindings, effect: StatementEffect
    ) throws(StoreFailure) {
        try checkStage(of: effect)
        try StatementRunner.run(statement, bindings, on: connection)
        record(effect)
    }

    /// For a conditional write to a table whose only effect is on the rows it matches. Check the projection
    /// stage even if the predicate matches nothing. Ordinary writes keep their unconditional marks.
    package mutating func execute<S: StoreStatement>(
        _ statement: S, _ bindings: S.Bindings, effectIfMatched effect: StatementEffect
    ) throws(StoreFailure) {
        try checkStage(of: effect)
        try StatementRunner.run(statement, bindings, on: connection)
        do {
            if try connection.changes() > 0 { record(effect) }
        } catch {
            throw StoreFailure(error)
        }
    }

    /// Runs a query; reads see this transaction's own writes.
    package func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row] {
        try StatementRunner.rows(statement, bindings, on: connection)
    }

    /// Isolates one room's work: on a thrown failure, rolls back to the savepoint, discards the dirty marks
    /// recorded inside it, and rethrows.
    ///
    /// The marks to discard come from a journal of the marks the savepoint added, not from a saved copy of the
    /// dirty set, so entering and leaving a savepoint costs nothing in the size of the transaction (DC 6.4).
    package mutating func isolated<Value>(
        _ scope: DirtyScope, _ body: (inout WriteTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Value {
        try StatementRunner.script("SAVEPOINT isolated", on: connection)
        journal.open()
        do {
            let value = try body(&self)
            try StatementRunner.script("RELEASE isolated", on: connection)
            journal.release()
            return value
        } catch {
            for entry in journal.rollBack() {
                switch entry {
                case .dirty(let mark):
                    dirty.remove(mark)
                    pending[mark.scope.room]?.remove(mark)
                case .projected(let room, let marks): pending[room] = marks
                }
            }
            try StatementRunner.script("ROLLBACK TO isolated", on: connection)
            try StatementRunner.script("RELEASE isolated", on: connection)
            Log.store.debug("savepoint of \(scope.encoded, privacy: .private(mask: .hash)) rolled back")
            throw error
        }
    }

    /// Run a room's local projections in dependency order, inside its savepoint.
    /// Later projections see the earlier results. No output may feed the same stage.
    package mutating func projectRoom(_ room: RoomId) throws(StoreFailure) {
        let key = ScopeRoom.inside(room)
        guard pending[key] != nil else { return }
        for entry in registry.entries where entry.stage <= .perRoom {
            guard let inputs = pending[key]?.restricted(to: entry.inputs), !inputs.isEmpty else { continue }
            try apply(entry, inputs: inputs)
        }
        if let taken = pending.removeValue(forKey: key) {
            ranLocalProjections = true
            journal.record(.projected(key, taken))
        }
    }

    /// Complete remaining local work before running account-wide projections once.
    package mutating func finishProjections() throws(StoreFailure) {
        if case .finished = phase { return }
        guard !journal.isOpen else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "cannot finish projections inside a savepoint"))
        }
        for entry in registry.entries {
            var inputs = DirtySet()
            if ranLocalProjections && entry.stage <= .perRoom {
                for batch in pending.values { inputs.formUnion(batch.restricted(to: entry.inputs)) }
            } else {
                inputs = dirty.restricted(to: entry.inputs)
            }
            if !inputs.isEmpty { try apply(entry, inputs: inputs) }
        }
        phase = .finished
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
        if case .finished = phase {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "write after finishing projections"))
        }
        guard case .projection(let name, let stage) = phase, case .changes(let changes) = effect else {
            return
        }
        for kind in changes.keys where registry.reads(kind, by: stage) {
            Log.store.fault(
                "projection \(name.rawValue, privacy: .public) marked \(cases: kind), an input of its own or an earlier stage"
            )
            throw .projectionOrder(name)
        }
    }

    /// Runs one projection over its pending marks, counting the virtual-machine steps of its statements.
    private mutating func apply(_ entry: RegisteredProjection, inputs: DirtySet) throws(StoreFailure) {
        phase = .projection(entry.name, entry.stage)
        let stepsBefore = connection.virtualMachineSteps
        defer {
            let spent = connection.virtualMachineSteps &- stepsBefore
            projectionSteps &+= spent
            projectionStepsByName[entry.name, default: 0] &+= spent
            phase = .body
        }
        try entry.projection.apply(inputs, in: &self)
    }

    /// Adds the effect's marks to `dirty` and queues the new ones for the stages that read them, journaling them for
    /// an open savepoint.
    private mutating func record(_ effect: StatementEffect) {
        guard case .changes(let changes) = effect else {
            return
        }
        for (kind, scopes) in changes {
            for scope in scopes {
                let mark = DirtyMark(kind: kind, scope: scope)
                if dirty.insert(mark) {
                    if registry.reads(kind, by: .perRoom) { pending[scope.room, default: DirtySet()].mark(kind, scope) }
                    journal.record(.dirty(mark))
                }
            }
        }
    }
}

/// What part of a write transaction is running.
private enum TransactionPhase {
    /// The caller's body.
    case body
    case finished
    /// A projection's `apply`, with its name and stage.
    case projection(ProjectionName, ProjectionStage)
}
