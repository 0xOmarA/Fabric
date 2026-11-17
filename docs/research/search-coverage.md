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

# Part 2: a design for complete history

Written against the lead's provisional decisions of 2026-11-16 evening (old history keeps a small search record that
eviction never deletes; the note counts "can't be read yet" apart from "will never be readable"), the spec's rule 4
(`search-spec:docs/research/search-spec-proposal.md`, statements C1 to C9), choices O3 (the server searched
automatically for unencrypted gaps) and O5 (text inside files later), and the study of other messengers
(`search-spec:docs/research/search-coverage-others.md`).

## 2.1 Measuring coverage

Compare stored, readable and indexed events as history arrives. Account for keys and evictions separately.

## 2.2 The history fetch

**What it does.** For every joined conversation, page back from the newest gap of its main timeline to its start (or
to the visibility limit), placing each page as the store places any page, so it decrypts and indexes exactly as
scrolling does. Then the next gap. A room is done when its main timeline has no gap; the fetch is done when no room
has one.

**Built from what exists.** `PaginationDemand.searchBackfill(room)` already pages a room's gaps at request priority
`maintenance` until the gap ends, ten requests per demand, with the controller's single flight per room and direction,
its stale-result checks and its failure states on the gap row. The fetch adds only a driver: which room next, how fast,
and when to stop. It keeps no state of its own on disk: where each room stands is its gaps (their tokens are stored),
and a gap the controller made `unavailable` is a room that could not be fetched. So it resumes across launches with no
store change, and a killed fetch resumes at the same gap.

**Pace (polite on both servers' defaults).** Neither server limits `/messages` by default: Synapse's `rc_*` settings
cover sends, joins, invites, logins, registration and media, not history; tuwunel has no client limiter for it. Both
cap a page at 1,000 events (`MAX_LIMIT`, `LIMIT_MAX`). Synapse's cost of a page grows with its size and with the
room's state, so politeness is the client's choice:

- one fetch request in flight per account, at `maintenance` priority, so a person's scroll or a search result is
  always served first (the pagination class has 4 slots, priority-ordered);
- pages of 250 events;
- at most four request starts a second, which is 1,000 events a second at most; in practice the app's own work
  (2.1) sets the pace;
- a 429 pauses exactly that operation for the server's `retry_after` (`RateLimitGate`, 1 s to 1 h); a 5xx or a lost
  connection backs off per room at 30 s, doubling to 1 h; after six failures in a row the room is "couldn't download"
  until the next launch, a Try Again, or the person opening it. A gap the server answers with no progress three times
  is `unavailable` as today.

**Order: what the person is likeliest to search comes first.** The fetch walks age bands, not rooms: first every
conversation back 30 days, then 6 months, then 2 years, then everything. Within a band: direct conversations, then
conversations by the person's own use (opened and written recently, part C's use signals once they exist, the room
list's order until then), encrypted before unencrypted (the server can search unencrypted ones meanwhile, O3). A search
moves the rooms of its scope to the front for the band they are in (the original idea of DC 14.7), and so does
"Download Older Messages" (2.5). Within a room, newest gap first: a gap a limited sync left after the Mac was away is
filled before older history.

**Finite, and at rest when done.** The driver waits on the store's change feed, never on a timer, for: a new gap (a
limited sync), a room joined, the network or power coming back, a key source appearing. When no room has a gap it holds
nothing: no task, no timer. The only timers it ever holds are the backoffs of a failing room, which end at the sixth
failure. This meets the at-rest row another helper is writing: a fetch that is working is not at rest; a finished one
is.

**Who runs it.** The app only (`appOnly`), like every back-fill. The background agent never fetches history; while the
app is closed, nothing is downloaded for search.

### What it costs

| Figure | Per 10,000 messages | Per 1,000,000 messages |
|--------|---------------------|------------------------|
| Requests (pages of 250) | 40 | 4,000 |
| Bytes, unencrypted (measured 338 B a message) | 3.4 MB | 340 MB |
| Bytes, encrypted (estimate: the ciphertext of the payload in base64 plus about 250 B of envelope, 700 to 900 B a message) | 7 to 9 MB | 0.7 to 0.9 GB |
| The app's work today (100 to 280 a second) | 36 to 100 s | 1 to 3 hours |
| The app's work with the batch path (about 1,000 a second) | 10 s | about 17 minutes, plus the index's 30 core-minutes |
| Server time at the polite pace (raw: 3,000 events in 0.27 to 0.41 s on tuwunel) | about 1.4 s | about 2.5 minutes on tuwunel; Synapse not measured |
| Battery (one performance core at about 5 W for the app's work) | | today about 10 to 15 Wh, a sixth of a 72 Wh battery; with the batch path about 3 Wh |

### What to keep: the search record (decision 1)

The index can only stay complete if eviction does not delete what search needs. The record is one row per counted
message, in the search module, sealed as message text is today, and eviction of the event never deletes it (redaction
and leaving the room still do):

| Field | Why | Bytes |
|-------|-----|-------|
| document key (time << 16 + tie), the FTS5 rowid | order, the date filters | 8 |
| event ID, as text | opening the hit with `/context`, a stable link for programs | about 45 |
| room | scope, `in:` | 2 to 4 |
| thread root event ID, when in a thread | "Thread in #…", opening the thread | about 45 for a thread reply, 0 otherwise |
| sender | `from:`, the row's name and picture | 2 to 4 (interned user) |
| kinds, a bit set: text, notice, emote, image, video, audio, file, poll, sticker, location, has a link, mentions me, edited | `has:`, `is:`, the row's icon | 2 |
| content version | re-indexing on an edit | 8 to 32 |
| sealed text: body, file name, caption, poll answers, each as a field | the post-filter, highlighting, the row's text | the text plus 40 (nonce and tag) |

Measured today (1.7): `search_doc` 268 B, FTS5 271 B and keys 96 B per short message. With the event ID, thread root and
sender added, about 330 B plus the text, and the FTS5 part grows with the text (DC 14.3 estimates 400 B at 150 tokens).
**Per million messages: about 0.7 GB for short messages, about 1 GB for a company's usual length.** The whole events
would add 0.83 KB each measured unencrypted, 2 to 3 KB encrypted (ciphertext plus the sealed decrypted payload): 1 to 3 GB
more per million, which is why only the record is kept for history beyond eviction.

**Opening a hit whose event was evicted.** The result row is drawn from the record (sender, time, conversation, text,
kinds), so the results list never needs the event. Opening it asks `GET /rooms/{room}/context/{event}` with a limit of
20 (the `ContextLoader` of a permalink today): one request, about 7 KB unencrypted or 15 to 25 KB encrypted, decrypted
with keys this Mac still holds (eviction removes events, not keys), placed as an island, 100 to 300 ms on a good
network. While it loads the conversation opens at the hit with the hit's own row drawn from the record and the
skeleton rows of [C38] around it; offline the row stands alone with a line under it (proposed: "Messages around this
one will load when you're back online."). A server that no longer has the event (purged history) answers 404: the row
stays, with "The messages around this one are no longer on example.org."

## 2.3 Keys

| Source | When it is asked | For fetched history |
|--------|------------------|--------------------|
| The key backup, in full | Once a key that opens the backup is held: every room, newest activity first (`BackupRestoreJob`) | Most old messages decrypt as their page lands, because their sessions are already held. |
| The key backup, one session | The focused room and notification candidates (`BackupFetchKind`) | Not for fetched history (it would be one request per session); the full restore covers it. |
| The person's other devices | One `m.room_key_request` per session, after 10 s, only to own cross-signed devices (EI 1.22) | Changed: no request is opened for a session of a fetched page while a trusted backup exists or could be unlocked; otherwise requests go out at a bounded pace (at most 10 a minute per account), newest sessions first. A year of history can hold tens of thousands of sessions; one request each, at once, would flood every own device. |
| A history bundle shared on invite (MSC4268) | When the inviter shared one (`ImportBundleJob`) | Covers history before the person joined. |

**"Can't be read yet" or "will never be readable" (decision 2).** The rule, per message, from facts the encryption
store already keeps:

- **Never readable** when the reason is definitive: `withheld` (any code), `invalid`, `unsupportedAlgorithm`,
  `duplicateIndex`; or `sentBeforeJoin` and no bundle and no backup copy; or, for every other reason, **every source has
  been tried and said no**: the backup was checked and holds no usable copy (a full restore of the current version has
  finished for that room, or a single fetch answered "not held"), and either no other own trusted device exists or
  every one was asked and 7 days have passed with no key.
- **Can't be read yet** otherwise: a source remains untried, a request is under 7 days old, or the backup is locked.
  The note's "Show conversations" then offers what would open it: "Enter Recovery Key" when the backup is locked.
- A new source (the recovery key entered, a device verified, a new backup version) moves every "never" message whose
  reason is not definitive back to "yet" and tries again.

The coverage counters split `undecryptable` into these two (the search store step, version 3, the lead's to give).

## 2.4 What the person is told

**Per conversation, what the index must answer** (spec C4, C6): how far back it is searched, as one of: "all of it"
(the main timeline reaches the room start or the visibility limit, and nothing is waiting), "searched back to
12 March 2024" (the oldest message such that nothing between it and the live end is missing), "history not downloaded"
(nothing older than what sign-in brought has been fetched), with the two unreadable counts and the indexing count.
**Overall**: whether the fetch is running, paused and why, or finished, and what share of stored messages is
indexed (for "Still preparing search: 62%").

The note's sentences of spec 4.2 fill in from exactly these:

| Sentence | From |
|----------|------|
| "Searched back to March 2024 in 3 conversations." | the rooms in scope whose reach is a date; the date is the least-covered one's (C6) |
| "Older messages are still downloading." | the fetch is running and those rooms are in its plan |
| "12 messages in 2 conversations can't be read yet, so they weren't searched." | the "yet" counter over the scope |
| "40 messages in 1 conversation can't be decrypted, so they weren't searched." | the "never" counter |
| "Still preparing search: 62% of messages are searchable so far." | indexed ÷ (indexed + pending) |
| "Nothing turned up yet. More results will appear as older messages finish downloading." (decided) | an empty result while the note says history is downloading |

When the fetch is paused, the second sentence gives the reason instead (proposals for part A): "Older messages will
download when you're back online.", "…when your Mac is plugged in.", "…when there's more space on this Mac.",
"example.org stopped answering; Fabric will try again." and, when the person turned it off, "Downloading older
messages is off in Settings."

**Outside search** (point 3 of the study): one quiet line at the foot of the conversation list, in the footer's place
(the footer is another helper's), while the fetch runs: "Downloading older messages for search… 62%", where the share
is of the time span covered, summed over rooms (the message count is unknown until the end). It goes when the fetch
finishes, after showing "Older messages downloaded." for a few seconds. Paused: "Downloading older messages paused:
offline" (or "on battery", "disk almost full"). Could not finish: "Couldn't download older messages in 2
conversations." with Show, which opens Settings' list. The same status, with the per-conversation list, sits in
Settings › Storage under the toggle (2.5).

**Order of server and local results (O3).** For an unencrypted conversation whose history here has gaps, server pages
arrive while local results are already listed. Under "Newest" and "Oldest" the merged list is honest only down to the
oldest time the server has answered for: local hits older than that wait below a "Searching older messages…" row until
the next server page or the end, so a server hit never appears above a local hit it should follow. Under "Most
Relevant" the server's hits are stored, indexed and ranked by the local engine with the rest (C2), so there is one
ranking; a server hit the local matching rule rejects (Synapse stems words its own way) is dropped, so the two sides
never disagree on what matches. That last point is the lead's (2.8).

## 2.5 When the fetch runs, and what the person chooses

| Condition | Fetch | Reason shown |
|-----------|-------|--------------|
| Offline, or the path is constrained (Low Data Mode) or expensive (a phone's hotspot) | paused | offline / "on a limited connection" |
| On battery below 50%, or Low Power Mode on | paused | on battery |
| On battery at or above 50% | runs at half the pace (one request start a second) | |
| Free disk under 5 GB, or the search records would pass the storage budget | paused | disk almost full |
| In a call | paused until the call ends | (no line: a call is short) |
| Thermal state serious or critical | paused | (no line) |
| The person scrolling or searching | runs, behind them (maintenance priority) | |

Settings › Storage gains, per account: **"Download older messages for search"** (on by default), with the status line
and "Show Conversations" (each incomplete one with its limit and reason), and a size line for search apart from
messages. Turning it off stops the fetch at once and the note says so.

**"Download Older Messages" in "Show Conversations"** (point 5): yes. It moves that conversation to the front of the
fetch and, if the fetch is paused only for battery or turned off, fetches that one conversation anyway, because the
person asked. It never adds a second request in flight, so it costs the server nothing more than the fetch would; for
the person it costs that conversation's bytes (2.2) sooner. Offline and a full disk still stop it, and the row says
why.

## 2.6 The owner's kind of account: what is covered when

A company server, about 300 conversations, most encrypted, a few very large; take 1,000,000 messages over three years,
with 3% in the last 30 days, 15% from 30 days to 6 months, 50% from 6 months to 2 years and 32% older. The backup's
key is held (the owner signs in with SSO and a recovery key), so keys follow the pages.

| After | Today | The fetch at today's speed (about 100 a second through the app) | With the batch path (network-paced, about 500 to 1,000 a second) |
|-------|-------|------------------------------------------------------------------|------------------------------------------------------------------|
| 10 minutes | 6,000 messages, 0.6% | the last 30 days everywhere (30,000) and the start of the next band | the last 6 months everywhere (180,000), 18% |
| 1 hour | 0.6% | the last 6 months in most conversations, about 36% | everything back 2 years, about 68%, and most of the rest |
| 1 day of the app being open | 0.6% | all of it (about 3 hours of work) | all of it (about 20 to 35 minutes) |

"Covered" here means findable; messages whose keys never come are counted and named, not covered. On battery the
times double; offline they stop.

## 2.7 Sign-out, a second account, a newer store

- **Sign-out** removes the account directory, store included (`LocalWipe`), so the records and the fetch's progress go with it; the next sign-in starts
  again. Nothing of search is kept outside the account's store.
- **A second account** has its own store, its own fetch and its own records. Two fetches run one at a time, the account
  in the window first, so the two never compete for the network and the writer of each is its own.
- **A store written by a newer version** is opened read-only by the older build, with a banner, and nothing is written
  or deleted (`schemaTooNew`, process doc's downgrade row), so no fetch runs and no record changes; search still
  answers from what is there. The newer build's search step (version 3: the record and the split counters) moves today's `search_doc`
  into records; the fetch itself keeps no state of its own and resumes from the gaps.

## 2.8 The interface to the index (for part C)

What the history path hands the engine per message, whatever the engine's shape:

```swift
/// One counted message, as the classifier sees it after decryption and the winning edit.
struct SearchRecordInput {
    let event: EventId
    let room: RoomId
    let threadRoot: EventId?
    let sender: UserId
    let time: ServerInstant          // clamped as the document key is today
    let contentVersion: [UInt8]
    let kinds: SearchKinds            // option set: text, notice, emote, image, video, audio, file, poll, sticker, location, link, mentionsMe, edited
    let fields: [SearchField: String] // body, fileName, caption, pollAnswers
}
// and: delete(event) on redaction or leaving; nothing on eviction of the event.
```

What search needs back per room, for the note and for programs' `coverage` block: the counts of indexed, pending,
"can't be read yet" and "never readable" messages, and how far back the room is covered. Today's index answers all but
the split counts already: the counters live in `search_coverage`, and the oldest covered message can be read from the
newest gap of the room's main timeline. So this side works with today's index, and the engine need only keep the
counters exact in the same transaction as its documents, as `IndexTransition` does now.

## 2.9 The way there, branch by branch

| # | Branch | What | Stores | Needs the lead? |
|---|--------|------|--------|-----------------|
| 1 | `search-coverage-reach` (started) | Each room's coverage says how far back it is searched (a date, all of it, or not downloaded), read from the timeline's newest gap; tests over the store | none | no |
| 2 | `unread-skips-history-pages` | `UnreadCounts` leaves a page placed before the read position alone (half of today's cost of every history page, scrolling included) | none | FabricSync's owner |
| 3 | `search-history-fetch` | The driver of 2.2: bands, order, pace, pauses, the change-feed wake, finite; a report figure and an at-rest test | none (state is the gaps) | the defaults of 2.5 |
| 4 | `search-history-batch` | History pages go to the index job instead of the inline budget; pages of 250; the profile re-run as its proof | none | no |
| 5 | `search-record` | The record of 2.2 that eviction keeps, the split unreadable counters, opening an evicted hit through `/context` | search 3 (with part C's use signals, one step) | version |
| 6 | `search-history-keys` | Bounded key requests for fetched history; the "never readable" rule of 2.3 | encryption, if the rule needs a stored "tried at" (likely not: the request rows and restore progress hold it) | maybe a version |
| 7 | `search-history-status` | The note's sentences, the quiet line, the Settings toggle and "Download Older Messages" | none | part A's words, the window's owner |
| 8 | `search-file-text` | Text inside files already on this Mac: PDFKit's `PDFDocument.string`, `NSAttributedString` for Word and RTF, Vision's on-device text recognition for images (tens of milliseconds a picture on this Mac's Neural Engine); a document kind of its own under the message's record; no downloads only for this | search (one more step) | O5: after the engine |

## 2.10 Choices for the lead

| Choice | What I would pick | Why |
|--------|-------------------|-----|
| The fetch on by default | On | Rule 4 cannot hold otherwise; the costs of 2.2 are a few hundred MB to 1 GB of download once |
| On battery | Half pace at or above 50%, paused below and in Low Power Mode | Apple pauses on battery entirely; half pace keeps a laptop-only person's search growing |
| Search records count toward the 4 GB budget | No: shown apart in Settings, with their own size | Otherwise a complete index makes eviction remove messages sooner, and the budget fights the fetch |
| A server hit the local rule rejects | Dropped | One rule of what matches; part E can count how often it happens |
| Key requests for fetched history without a backup | Ten a minute, newest first | Bounded, and still finds keys on the person's other Mac |
| The agent fetches while the app is closed | No | The agent is for staying current; a fetch is the app's |

## 2.11 What was not measured

- Encrypted history end to end (the seed cannot encrypt): the bytes per message and decryption are estimates.
- Synapse's time per page of 250 on a large room; the pace rule leaves room for it.
- The share of the system run's 29 s that is the host's PN and encryption projections versus the rig's settling.
- The batch path's numbers are estimates from the profile; branch 4 re-runs the same report as its proof.
