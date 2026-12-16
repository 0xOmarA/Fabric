internal import FabricStore

/// Rooms awaiting assignment to a catch-up episode.
enum PendingCatchUpSQL {
    /// Lists the rooms holding an episode's `pendingCatchUp` candidates, so a final segment reads and ranks its response
    /// room by room instead of holding every candidate row at once.
    /// Runs once per ranked episode.
    /// The rooms of one episode's pending candidates, in room order.
    /// Binds the episode.
    /// The SQL (3 is `CandidateState.pendingCatchUp.code`); served by `notify_candidate_episode` (`episode, room_nid,
    /// state`).
    static let roomsByEpisode: some HotQuery<Int64, RoomNid> = NotifyModule.hotQuery(
        "SELECT DISTINCT room_nid FROM notify_candidate WHERE episode = ?1 AND state = 3 ORDER BY room_nid"
    )

    /// Moves pending candidates to another episode (a stranded episode's candidates ranked into the current one).
    /// Runs once per stranded episode.
    /// Every `pendingCatchUp` candidate of one episode joins another, in one statement.
    /// Binds the adopting episode, then the stranded one.
    /// The SQL (3 is `CandidateState.pendingCatchUp.code`); served by `notify_candidate_episode`.
    static let adoptEpisode: some HotStatement<Parameters<Int64, Int64>> = NotifyModule.hotStatement(
        "UPDATE notify_candidate SET episode = ?1 WHERE episode = ?2 AND state = 3"
    )
}
