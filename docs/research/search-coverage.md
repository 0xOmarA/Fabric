# Search coverage: where search's data comes from

Part D of the search effort of 2026-11-16 (branch `search-coverage`). It covers rule 4 of the lead's bar: search answers
over the whole history the person may read, and where it cannot, it says exactly so.

Part 1 is what Fabric covers today, from reading the code at develop `935ceb115` and from one measurement against
tuwunel (`SearchCoverageReportTests`). Part 2 is a design for complete history.

## Why this matters more for Fabric than for Slack

Slack's servers hold every message in plain text and index it themselves. A Slack client stores almost nothing; its
search box sends the query to Slack and gets answers from the whole workspace. Fabric cannot work that way on the
owner's company server: most conversations are end-to-end encrypted, so the server holds only ciphertext and cannot
search it. Only a device with the keys can read a message, so only the Mac can index it, and the Mac can index only
what it has downloaded and decrypted. A perfect search engine over a tenth of the history is still a bad search: the
person looks for last spring's decision, gets nothing, and nothing tells them that Fabric never looked there.

---

# Part 1: what is covered today

## 1.1 The five facts that matter most

1. **Nothing downloads history for search.** The design describes a back-fill (DC 14.7: "rooms the user searched
   whose coverage is `gapsRemain`" get a `searchBackfill` mark that a `gapPrefetch` job turns into paging), but it
   was never connected: `SearchBackfill.markSearched` has no caller outside one unit test, no `gapPrefetch` job exists,
   and no production code issues `PaginationDemand.searchBackfill` or `.unreadGap`. Older history arrives only when
   something asks for it: the person scrolls, opens a search result, a permalink, a thread or the media gallery, jumps
   to a date, a connected program reads a conversation, the notification gap fill pages a gap after the notification
   horizon, or a server search page arrives (unencrypted conversations only).
2. **A first sign-in can search a few percent of the account.** On the measured account (14,540 messages in 34
   conversations) a fresh sign-in can find **4.1%** (600 of 14,540; 4.8% of the unencrypted ones) of the messages, the same after ten minutes, because
   nothing is fetched while the person does nothing. Scrolling three screens up in five conversations raises it to
   **8.6%** (section 1.7).
3. **The index can only shrink below what the store holds, never grow past it.** Documents live in the account store
   beside the events, and eviction deletes both. With the default settings (4 GB budget, "Keep all encrypted history on
   this Mac" off) a conversation not opened for 30 days loses everything but its newest 5,000 events once the store is
   over budget, and its old messages leave search with them. Nothing fetches them again.
4. **The person is never told that history is missing.** The coverage note says "Encrypted conversations are searched
   on this Mac." and "2 are still being indexed."; it never says how far back a conversation is covered. A per-room
   `CoverageLabel.partialHistory` exists in the results code but nothing draws it. And a message whose key never comes
   is counted as "still being indexed", forever.
5. **Encrypted history has two walls, not one**: the events must be fetched, and each must find its key. Keys already
   flow well for stored events (the full key-backup restore, on-demand backup fetches, requests to the person's own
   devices, and re-decryption that re-indexes in the same transaction); what is missing is the fetch.

## 1.2 A message's path into the index

```
 /sync, a page, a context island, a server search page
          │  (FabricSync places the event in the store, in one write transaction)
          ▼
 SearchIndex projection (Sources/FabricSearch/Index/SearchIndex.swift, SearchIndexRun.swift)
   runs in the same transaction, on the dirty events of timeline, decryption, relations, redactions
          │
          ├─ SearchClassifier: not a message type, a state event, an edit, redacted → not counted (no row)
          ├─ malformed, or no text after projection → document without text ("unindexable")
          ├─ m.room.encrypted with no stored decryption → search_pending(awaitingPlaintext) ("waiting for keys")
          └─ text → if the transaction's budget lasts (64 documents, each ≤ 4 KB of text):
                      tokens hashed, search_doc (sealed text) + search_fts written now ("indexed")
                   else search_pending(overBudget)
                                │
                                ▼
          searchIndex job (Jobs/SearchIndexJob.swift): app only, 200 documents per chunk, newest first
```

Every counted event has exactly one row (a document or a pending row), and the per-room counters in
`search_coverage` (indexed, pending, undecryptable, unindexable, and `reaches_start`) move by exact deltas in the same
transaction (`IndexTransition`). That bookkeeping is sound; the gaps are elsewhere.

| When | What happens | Where |
|------|--------------|-------|
| On arrival | Indexed inline within the 64-document budget, the rest by the job. The projection also runs in the background agent's writes; the agent never runs the job (`appOnly`), so the overflow waits until the app runs. | `SearchIndexRun.apply`, `SearchIndexJob.drainPolicy` |
| On decryption | Every event the decryption service resolves marks `decryption`; the projection re-examines it in the decrypting transaction. | `RedecryptJob`, `DecryptionService+Event` |
| Key arriving later | A room key by to-device, a forwarded key from an own device, the on-demand backup fetch (the focused room and notification candidates), or the full backup restore (every room, newest activity first, once a key that opens the backup is held): each merges the session, re-decrypts the waiting events, and they are indexed then. | `InboundSessionMerge`, `BackupFetchKind`, `BackupRestoreJob` |
| After an edit | The original's document is re-written with the winning edit's `m.new_content`; the edit itself is not counted. | `SearchClassifier.editedContent` |
| After a deletion | Redaction, eviction and leaving a room remove the documents inline, always. | `IndexTransition.removeDocument`, `SearchEviction` |
| In threads | Thread replies are messages like any other and are indexed; nothing filters on the thread relation. | `SearchClassifier` |

### Where a message can fall out for good

| Way out | How often | What the person sees today |
|---------|-----------|----------------------------|
| Never downloaded: older than the 20 newest events a room had at sign-in, or inside a gap a limited sync left, and never scrolled to | Almost all old history (1.7) | Nothing. The coverage note does not mention it. |
| Evicted (store over budget, conversation not opened for 30 days, beyond its newest 5,000 events; encrypted conversations included unless the setting is on) | Large accounts, after the 4 GB budget is reached | Nothing. The room's reach becomes "gaps remain" again. |
| Its key never comes (sent before this device joined, withheld, no backup, no other device holds it) | Every encrypted room from before the first device of this account, unless the backup holds the key | "N are still being indexed", forever: `waitingForKeys` is added to `indexing` in `SearchResultsViewController` (line 591). |
| A pending row that failed five times (no free document key near its millisecond, or the room not interned) | Rare | Counted as "still being indexed" forever (`DrainablePendingQuery`: `attempts < 5`). |
| A stored decryption whose payload no longer parses | Rare (a damaged row) | Counted as waiting for keys. |

## 1.3 How far back the store reaches

| Situation | What the store holds of a conversation | Source |
|-----------|----------------------------------------|--------|
| First sign-in | The skeleton sync asks for 1 event per room, then the bootstrap snapshot for the 20 newest (`SyncFilterLimits`: live and snapshot 20, skeleton 1), merged where they overlap. Nothing older. | `SyncFilter.swift`, `BootstrapJob.swift` |
| Live | Each `/sync` response carries up to 20 events per room. A room with more since the last response gets a gap. | `SyncFilterLimits.liveCount` |
| A gap after being away | The notification gap fill pages back through a gap after the room's notification horizon, 100 events a page, so notifications are decided correctly; it stops at the horizon. | `NotificationGapFillKind` |
| A conversation the person scrolled | Each scroll demand pages 50 events at a time until 30 rows that render were added, at most 10 requests per demand. History reaches exactly as far as the person scrolled. | `PaginationController`, `PageSize.visible` |
| Search results from the server | Each result and 3 events of context on each side, stored as an island and indexed. | `ServerSearch`, `ServerSearchIslands` |
| Opening a search result or a link | The event and its context, as an island. | `ContextLoader` |
| A connected program reading a conversation | `read_messages` fills the gap it reaches, as a scroll would. | `FillHistory.swift` |
| A conversation never opened, after any length of time | The 20 newest events of sign-in, plus whatever live sync and notification fills added since. | (nothing else fetches) |

Nothing fetches older history without someone asking. The paging machinery for it is there and sound: a
`PaginationDemand.searchBackfill(room)` already exists with the maintenance profile (pages of 100, request priority
`maintenance`, until the gap ends, 10 requests per demand), and the integration contract test exercises it; it is
simply never asked for.

## 1.4 "Search Older Messages on the Server"

What it covers: unencrypted conversations in the search's scope whose stored history has gaps. `POST /search` with
`room_events`, newest first, 3 events of context on each side, 9 results per page (so each page fits one transaction's
inline indexing budget). Each page is stored as islands and indexed, so the next local query finds the same messages,
and opening a result needs no further request. A hit only the server found carries the "On Server" chip. A server that
answers 404 or 405 hides the row ("example.org doesn't search older messages.").

What it cannot cover: any encrypted conversation. The server holds only ciphertext. A scope of encrypted conversations
shows no server row at all, only the coverage note. There is no server-side workaround: this is the protocol's design.

What the person is told: the footnote "example.org searches the history of unencrypted conversations.", and the
coverage note. Nothing tells them which encrypted conversations are missing which part of their history.

Two smaller observations for part B and the spec helper: the server's search may use a different matching rule from
the local one (Synapse uses Postgres full-text with stemming, or SQLite FTS), so the same query can find different
messages on the two sides; and the merged list orders server and local hits by time, which is honest only while the
results are listed newest first (part 2.7).

## 1.5 What is findable besides message text

| Thing | Findable? | How |
|-------|-----------|-----|
| Text of messages, notices, emotes | Yes | Plain projection of `formatted_body` or `body`, reply fallback stripped, spoiler and code text included, mentions as name and ID (`SearchTextExtraction`) |
| File names | Yes, when they differ from the body (`filename` appended); the body of a file message is usually its name | Same document |
| Captions of images, videos and files | Yes | Same document |
| The Files tab | Media and files whose name or caption matches, from the gallery query over stored events | DESIGN 3.6.3 |
| Text inside files (PDF, documents, text in images) | No | Not read at all |
| Link titles and descriptions | No | URL previews are not indexed; the URL's own characters are, through trigrams of the body |
| Poll question and answers | Yes | `PollStartContent` |
| Stickers, locations | Their `body` | |
| A conversation's name, aliases and topic | Yes, as a conversation result | Plaintext directory tables `room_directory_tri`/`_word` (DC 14.6) |
| Members' names in direct and small rooms (up to 10 members) | Yes, as part of the conversation result | Same tables |
| People | Members of joined rooms and direct partners, plus the server's user directory and a profile lookup for a full user ID | `people_tri`/`_word`, `ServerPeopleDirectory` |
| Name and topic changes | Only when the server search finds them (unencrypted rooms) | DESIGN 3.6.3 "a name or topic change the server found" |
| Reactions, read receipts | No | |

## 1.6 What the storage choices do to coverage

Settings › Storage holds two things: the store budget (default 4 GB) and "Keep all encrypted history on this Mac" (off by
default). The compaction job (`CompactionPolicy.standard`) evicts when the store is over budget, from conversations not
opened for 30 days, keeping each one's newest 5,000 events. With the setting off, encrypted conversations are evictable
too, and those are exactly the ones the server cannot search for the person. `SearchEviction.eventsDeleted` removes
their documents in the same chunk and turns the room's reach back to "gaps remain". The index's own size counts
toward the same budget, so a complete index makes eviction come sooner (part 2.3 has the bytes).

A search index that must cover all history cannot share an eviction rule with the event store. Part 2 proposes that
search keep its own small record of each message, which eviction of the event does not delete.

## 1.7 The gap, measured

`Tests/FabricSystemTests/FinalGates/SearchCoverageReportTests.swift` (a report suite; `FABRIC_REPORT=1`) signs an
app-role host in to a generated account on a tuwunel of its own, as the first-sync measurement does, and reads the
account store's `search_coverage` from outside the host.

The account (`Tests/Peers/seed/seed_search_coverage.py`, cached like the large account): 34 conversations, 14,540
messages, in a company's long-tailed shape:

| Conversations | Messages each | Kind |
|---------------|---------------|------|
| 2 | 3,000 | unencrypted channels |
| 6 | 600 | unencrypted channels |
| 12 | 120 | unencrypted channels |
| 10 | 150 | direct conversations (unencrypted) |
| 4 | 500 | encrypted channels whose keys no device holds |

Run the coverage report against the generated account to measure indexing progress. Record results locally.

