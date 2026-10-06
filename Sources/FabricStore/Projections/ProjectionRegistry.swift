/// The projections of one store, ordered by stage, with the stage rule checked at registration (backbone 2.3).
///
/// A projection may only feed projections of strictly later stages: registration refuses a projection whose
/// output is an input of a projection at the same or an earlier stage, and `WriteTransaction` refuses at run
/// time any mark a running projection makes into such an input (`StoreFailure.projectionOrder`).
package struct ProjectionRegistry: Sendable {
    /// Every projection, sorted by stage; registration order within a stage.
    let entries: [RegisteredProjection]
    /// The stages whose projections read each kind, in run order: where a write transaction queues a new mark for
    /// later projection runs (`ProjectionBacklog`), read once per mark rather than searched among the entries.
    let stagesReading: [InputKind: [ProjectionStage]]
    /// The kinds the projections of each stage read: what a stage takes from a partition of the dirty set it has not
    /// taken from before (`ProjectionBacklog`).
    let stageInputs: [ProjectionStage: Set<InputKind>]

    /// Registers `projections`, checking unique names and the stage rule.
    package init(_ projections: [any Projection]) throws(ProjectionRegistryError) {
        let entries = projections.map(RegisteredProjection.init)
        var seen: Set<ProjectionName> = []
        for entry in entries {
            guard seen.insert(entry.name).inserted else {
                throw .duplicateName(entry.name)
            }
        }
        for producer in entries {
            if let consumer = entries.first(where: { $0.inputs.contains(producer.output) && $0.stage <= producer.stage }) {
                throw .outputConsumedAtOrBeforeItsStage(producer: producer.name, consumer: consumer.name)
            }
        }
        self.init(
            sorted: entries.enumerated()
                .sorted { ($0.element.stage, $0.offset) < ($1.element.stage, $1.offset) }
                .map(\.element))
    }

    /// A registry without projections.
    package static let empty = ProjectionRegistry(sorted: [])

    /// The registered names in run order.
    package var names: [ProjectionName] { entries.map(\.name) }

    /// The projections of one stage, in registration order.
    func entries(in stage: ProjectionStage) -> [RegisteredProjection] {
        entries.filter { $0.stage == stage }
    }

    /// The projections that declare `kind` as an input.
    func consumers(of kind: InputKind) -> [RegisteredProjection] {
        entries.filter { $0.inputs.contains(kind) }
    }

    /// Wraps entries already sorted and checked, indexing the stages that read each kind and the kinds of each stage.
    private init(sorted entries: [RegisteredProjection]) {
        self.entries = entries
        var readers: [InputKind: Set<ProjectionStage>] = [:]
        var inputs: [ProjectionStage: Set<InputKind>] = [:]
        for entry in entries {
            inputs[entry.stage, default: []].formUnion(entry.inputs)
            for kind in entry.inputs {
                readers[kind, default: []].insert(entry.stage)
            }
        }
        stagesReading = readers.mapValues { $0.sorted() }
        stageInputs = inputs
    }
}

/// One registered projection with its static description read once.
struct RegisteredProjection: Sendable {
    /// The projection.
    let projection: any Projection
    /// Its name.
    let name: ProjectionName
    /// Its stage.
    let stage: ProjectionStage
    /// Its inputs.
    let inputs: Set<InputKind>
    /// Its output kind.
    let output: InputKind

    /// Reads the static description of `projection`.
    init(_ projection: any Projection) {
        let type = type(of: projection)
        self.projection = projection
        name = type.name
        stage = type.stage
        inputs = type.inputs
        output = type.output
    }
}

/// Why a set of projections cannot be registered.
package enum ProjectionRegistryError: Error, Sendable, Equatable {
    /// Two projections share a name.
    case duplicateName(ProjectionName)
    /// `producer`'s output is an input of `consumer`, which runs at the same or an earlier stage.
    case outputConsumedAtOrBeforeItsStage(producer: ProjectionName, consumer: ProjectionName)
}
