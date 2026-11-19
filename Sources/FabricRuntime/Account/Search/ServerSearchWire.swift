internal import FabricAPI
internal import FabricCore
internal import FabricSearch

/// The `POST /search` request of one server search page (DC 14.9): `room_events` with the user's term, a filter
/// restricted to the eligible rooms and limited to the results whose context fits one transaction's inline index
/// budget, `order_by: recent` (the local order) and `event_context` of 3 events before and after, with the senders'
/// profiles (`include_profile`), which name a sender known only from history on their result (owner report R14).
///
/// The one file of FabricRuntime that reads the search term out of its `UserText` wrapper, to put it on the wire
/// (lint L5, `scripts/reveal-allowlist.txt`); nothing here logs.
enum ServerSearchWire {
    /// The generated endpoint for `request`.
    static func endpoint(for request: ServerSearchRequest) -> Search {
        let categories = SearchRequestSearchCategoriesRoomEvents(
            searchTerm: request.term.revealForDisplay(),
            filter: SearchRequestSearchCategoriesRoomEventsFilter(limit: Int64(ServerSearchRequest.resultLimit), rooms: request.rooms),
            orderBy: .recent,
            eventContext: SearchRequestSearchCategoriesRoomEventsEventContext(
                beforeLimit: Int64(ServerSearchRequest.contextBefore), afterLimit: Int64(ServerSearchRequest.contextAfter),
                includeProfile: true))
        return Search(nextBatch: request.batch?.token, request: SearchRequest(searchCategories: SearchRequestSearchCategories(roomEvents: categories)))
    }
}
