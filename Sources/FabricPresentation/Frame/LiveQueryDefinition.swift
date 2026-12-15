package import FabricCore
package import FabricStore

/// What one live view-model query reads, how it decides which commits concern it, and the pure builder that turns
/// a page into what the view shows (ES 1.8.3).
///
/// A definition is a value with no state of its own. `LiveQuery` runs `read` on one reader snapshot and `build`
/// right after it, both off the main actor, so the main actor only assigns the finished output. `build` gets the
/// output the view shows now, so it can compute the diff the table applies (inserts, removals, moves, updates by
/// identity).
///
/// ```swift
/// struct RoomListDefinition: LiveQueryDefinition {
///     var interest: Set<InputKind> { [.summary, .unreadCounts, .roomListOrder] }
///     func touches(_ changes: DirtySet, parameters: RoomListParameters) -> Bool { ... }
///     func read(_ parameters: RoomListParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomListPage { ... }
///     func build(_ page: RoomListPage, parameters: RoomListParameters, prior: Prior<RoomListOutput>) -> RoomListOutput { ... }
/// }
/// ```
nonisolated package protocol LiveQueryDefinition: Sendable {
    /// What the view asks for: a filter, a window anchor, a search text. A change starts a new generation, and
    /// results of older generations are discarded.
    associatedtype Parameters: Sendable & Equatable
    /// What one snapshot read returns.
    associatedtype Page: Sendable
    /// What the builder produces for the view.
    associatedtype Output: Sendable

    /// The input kinds whose commits may concern the query (its change-feed subscription).
    var interest: Set<InputKind> { get }

    /// Whether a commit's changes concern the query with `parameters`.
    func touches(_ changes: DirtySet, parameters: Parameters) -> Bool

    /// The page for `parameters`, read inside one snapshot.
    func read(_ parameters: Parameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Page

    /// A query that can extend the same snapshot may consult what is shown. It must
    /// verify the version and the parameters before reusing any data from it.
    func read(_ parameters: Parameters, prior: Prior<Output>, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Page

    /// The view's output for `page`, with the diff from `prior`, the output the view shows now.
    func build(_ page: Page, parameters: Parameters, prior: Prior<Output>) -> Output
}

extension LiveQueryDefinition {
    /// Most queries read a whole new page even when they have previous output.
    nonisolated package func read(_ parameters: Parameters, prior: Prior<Output>, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Page {
        try read(parameters, in: snapshot)
    }
}

/// The output a builder diffs against.
nonisolated package enum Prior<Output: Sendable>: Sendable {
    /// Nothing has been shown yet: the first build inserts everything.
    case nothingShown
    /// The output the view shows now.
    case shown(Output)
}

/// Which commits concern a query: the marks of its kinds inside one room, or anywhere, with the coarse record of
/// another process's commit (every kind at account scope, backbone 2.5) counting as touching everything.
nonisolated package enum ChangeMatch {
    /// Whether `changes` marks one of `kinds` inside `room` or at account scope.
    package static func touches(_ changes: DirtySet, kinds: Set<InputKind>, room: RoomId) -> Bool {
        !changes.restricted(to: kinds, .room(room)).isEmpty || touchesAccount(changes, kinds: kinds)
    }

    /// Whether `changes` marks one of `kinds` at any scope.
    package static func touches(_ changes: DirtySet, kinds: Set<InputKind>) -> Bool {
        !changes.restricted(to: kinds, .everything).isEmpty
    }

    /// Whether `changes` marks one of `kinds` at account scope.
    package static func touchesAccount(_ changes: DirtySet, kinds: Set<InputKind>) -> Bool {
        kinds.contains { changes.scopes(of: $0).contains(.account) }
    }
}
