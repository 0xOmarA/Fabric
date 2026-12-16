internal import FabricCore
internal import FabricStore

/// Lists the rooms holding an episode's `pendingCatchUp` candidates, so a final segment reads and ranks its response
/// room by room instead of holding every candidate row at once.
/// Runs once per ranked episode.
enum PendingRoomsQuery: StoreQuery, NotifyStatement, HotStatement {
    /// The rooms of one episode's pending candidates, in room order.
    case ofEpisode

    /// The episode.
    typealias Bindings = Int64
    /// The room.
    typealias Row = RoomNid

    /// The SQL (3 is `CandidateState.pendingCatchUp.code`); served by `notify_candidate_episode` (`episode, room_nid,
    /// state`).
    var sql: StaticString { "SELECT DISTINCT room_nid FROM notify_candidate WHERE episode = ?1 AND state = 3 ORDER BY room_nid" }
}

/// Moves pending candidates to another episode (a stranded episode's candidates ranked into the current one).
/// Runs once per stranded episode.
enum PendingEpisodeWrite: NotifyStatement, HotStatement {
    /// Every `pendingCatchUp` candidate of one episode joins another, in one statement.
    case adopt

    /// The adopting episode, then the stranded one.
    typealias Bindings = Parameters<Int64, Int64>

    /// The SQL (3 is `CandidateState.pendingCatchUp.code`); served by `notify_candidate_episode`.
    var sql: StaticString { "UPDATE notify_candidate SET episode = ?1 WHERE episode = ?2 AND state = 3" }
}
