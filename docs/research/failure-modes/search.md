# Failure modes: search

Scope: message search (server-side /search for unencrypted rooms, local
index for encrypted rooms), the room filter and quick switcher, people and
user-directory search, room-directory and space-hierarchy search, emoji and
settings search, and the consistency of search results with edits,
redactions and retention.

## Overview

The digest matched 1,804 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 856 | synapse | 62 |
| element-ios | 182 | matrix-rust-sdk | 59 |
| element-android | 125 | element-desktop | 58 |
| matrix-react-sdk | 115 | element-meta | 40 |
| element-x-ios | 96 | matrix-js-sdk | 24 |
| element-x-android | 85 | hydrogen 7, sydent 6, element-call 4, ios-sdk 4 | |
| riot-android | 77 | MAS 2, swift components 1, vodozemac 1 | |

By year: 2015=16, 2016=141, 2017=142, 2018=69, 2019=113, 2020=218,
2021=193, 2022=247, 2023=247, 2024=164, 2025=106, 2026=148.

How it evolved:

- 2015-2018: search was server-side only. In E2E rooms it silently returned
  nothing (element-web#4982), server results were unreliable (Synapse
  dropped stop words, #4950; search "almost completely unusable", #5666;
  CORS errors, #5517), Chinese found nothing (#6923), the invite dialog's
  user search froze the UI (#813, #3713) and the room filter could freeze
  the app (#7926).
- 2019-2022: Element Desktop added Seshat, a Rust/Tantivy full-text index of
  decrypted events in a separate SQLCipher database, desktop only. It brought
  a long tail of failures: initialisation errors (element-desktop#904, 45
  comments), separate passphrase in the keyring, "database is locked" and
  corruption, native-module crashes, glibc incompatibilities, partial
  indexes, crawler loops (element-desktop#959), query syntax errors on
  multi-word queries (element-web#20586), and no warning when the index was
  incomplete (#32253).
- 2023-2026: Seshat failures continued (query errors on quotes and colons in
  2025, #29328, #31614; neon `unwrap` panics popping a dialog after every
  sync, #33501; "database is locked" in 2026, #33376). Element X has no
  message search at all yet (requested in element-x-android#6557); its room
  list search depended on the sliding-sync window and missed rooms
  (element-x-ios#3365). The spotlight dialog closed when typing fast after a
  React upgrade (element-web#28493 and five duplicates).

Fabric has to search encrypted rooms locally from day one. The lesson from
Seshat is that the index must not be a second, separately keyed,
separately crashing database that can disagree with the event store.

---

## SEARCH-01. Separate, fragile local index for encrypted search (initialisation, keys, locks, corruption, crashes)

- **Severity / frequency:** critical, chronic (2020-2026). **ARCHITECTURAL.**
- **Symptom:** "Message search initialisation failed, check your settings";
  "DatabaseUnlockError: Invalid passphrase" (a passphrase the user never
  set); the app crashes seconds after launch getting the index passphrase
  from the secret store; "db locked" and "corrupt db" errors; segfaults in
  the native module; "Event indexer threw an unexpected error: called
  Result::unwrap() on an Err value: SendError" after every /sync, making the
  app unusable until restart; searching all rooms crashes the desktop app;
  in 2026 "Sqlite database error: database is locked".
- **Root causes:** Seshat is a second database (SQLCipher plus a Tantivy
  index) with its own passphrase stored in the OS keyring (DESKTOP-01), its
  own lifecycle and its own process boundary (Neon native module); its state
  can diverge from the event store; failures in it were either swallowed
  (silent non-indexing) or, after a change, surfaced on every sync
  (element-web#33501); it was built against specific glibc/Electron versions.
- **Affected:** Element Desktop 2020-2026.
- **Evidence:**
  - https://github.com/element-hq/element-desktop/issues/904 ("Message search initialisation failed"; 45 comments)
  - https://github.com/element-hq/element-desktop/issues/1822 (2024: still "initialisation failed")
  - https://github.com/element-hq/element-web/issues/21158 (event index failed to initialise)
  - https://github.com/element-hq/element-web/issues/20836 (DatabaseUnlockError: invalid passphrase)
  - https://github.com/element-hq/element-web/issues/24300 (crash getting index passphrase from secret store)
  - https://github.com/element-hq/element-web/issues/14229 (Seshat DB error disables search)
  - https://github.com/element-hq/element-web/issues/12791 ("db locked" and "corrupt db" errors)
  - https://github.com/element-hq/element-web/issues/13123 (search failures from locked and malformed DB)
  - https://github.com/element-hq/element-web/issues/33376 (2026: "database is locked")
  - https://github.com/element-hq/element-web/issues/33501 (indexer error dialog after every sync)
  - https://github.com/element-hq/element-web/issues/16140 (desktop crash caused by Seshat)
  - https://github.com/element-hq/element-web/issues/16995 (search all rooms crashes desktop)
  - https://github.com/element-hq/element-web/issues/24981 (segfault: Seshat needs newer glibc)
  - https://github.com/element-hq/element-web/issues/32056 (search UI shouldn't search a broken index)
- **Why architectural:** where the index lives (same database and
  transaction as events, or a separate store), how it is keyed, and how it
  is kept consistent determine whether search can ever be trusted. It can't
  be retrofitted without migrating every user's data.
- **Fabric invariant:** the full-text index is an SQLite FTS5 table in the
  same database as the event store (external-content or contentless with
  rowid linkage), encrypted at rest with the same key, updated in the same
  transaction that stores or decrypts the event; there is no separate
  passphrase and no separate process. Index damage is detected
  (`integrity-check`) and repaired by rebuilding from the event store
  locally, without network, while search reports "rebuilding".
- **Regression test:** index 200k events; `kill -9` Fabric during heavy
  indexing 10 times; corrupt an FTS shadow table byte; restart: integrity
  check detects it, rebuild completes from local data, queries return the
  same results as before; the keychain double fails: search still works once
  the store is open (no extra secret).

## SEARCH-02. Incomplete index coverage: crawler stalls, depends on backup keys, and the UI doesn't say

- **Severity / frequency:** critical (users trust "no results"), chronic
  (2020-2025). **ARCHITECTURAL.**
- **Symptom:** searching an encrypted DM returns nothing for messages
  visible in history the user hasn't scrolled to, with no warning; older
  unencrypted messages in rooms that later enabled encryption aren't
  searchable; some rooms never fully indexed; the crawler loops forever on
  "Event has an invalid avatar URL"; indexing stalls because keys must come
  from online backup; a fresh desktop install doesn't index encrypted rooms;
  "no encrypted search results despite message index being available".
- **Root causes:** the crawler paginated history per room and stopped or
  looped on a single bad event (element-desktop#959); events that couldn't
  be decrypted were skipped and never revisited when keys arrived
  (element-desktop#2697); only encrypted events were indexed locally, while
  server search covered only unencrypted events (element-web#13682); coverage
  wasn't tracked or shown (element-web#32253).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/32253 (no warning when indexing is incomplete)
  - https://github.com/element-hq/element-desktop/issues/959 (indexing infinite loop on invalid avatar URL)
  - https://github.com/element-hq/element-desktop/issues/2697 (stuck indexing, keys needed from backup)
  - https://github.com/element-hq/element-web/issues/32347 (fails to index older messages in some rooms)
  - https://github.com/element-hq/element-web/issues/14407 (not indexing all messages in all rooms)
  - https://github.com/element-hq/element-web/issues/13682 (older unencrypted messages in E2E rooms not searchable)
  - https://github.com/element-hq/element-web/issues/32266 (no results despite index available)
  - https://github.com/element-hq/element-web/issues/28683 (search doesn't index encrypted rooms)
  - https://github.com/element-hq/element-web/issues/12896 (searching E2E rooms without index should error, not silently fail)
- **Fabric invariant:** every event stored locally (encrypted or not, live
  or back-paginated) is indexed when its plaintext becomes available; a UTD
  is indexed when its key arrives (driven by the PERF-02 session index);
  per-event failures are recorded and skipped, never block the room; each
  room has a coverage record (indexed range versus known history and
  remaining UTDs); background back-fill is resumable per room; search
  results state their coverage ("searched N of M rooms; history before X not
  yet indexed") and offer to continue.
- **Regression test:** nio creates a room with 1,000 messages including one
  with a malformed field and 50 encrypted with a key Fabric lacks; Fabric
  indexes: 949 searchable plus coverage showing 50 UTDs; deliver the key via
  backup: those 50 become searchable; a room that switched to encryption
  midway is searchable across the switch.

## SEARCH-03. Query parsing and tokenisation: syntax injection, no partial words, no CJK, case and diacritics

- **Severity / frequency:** major, chronic (2016-2026). **ARCHITECTURAL**
  (choice of tokenizer and query builder).
- **Symptom:** searching for `"foo bar"` or anything with quotes pops an
  error; a query containing a colon or URL fails with "FieldDoesNotExist(https)";
  multi-word queries fail with "Query is invalid. SyntaxError"; "test" doesn't
  find "testing"; Chinese and Japanese find nothing; Russian case-insensitive
  search fails; server search is case-sensitive outside English, ignores
  accents, drops stop words, can't find "C++20", URLs or "foo.png".
- **Root causes:** raw user input passed to the Tantivy query parser (whose
  syntax treats `field:`, quotes and operators specially); default
  tokenizers splitting on whitespace and punctuation (no CJK segmentation,
  no substring); Synapse's PostgreSQL full-text search with English
  configuration.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/29328 (quotes in search trigger an error popup)
  - https://github.com/element-hq/element-web/issues/31614 (colon in query: FieldDoesNotExist)
  - https://github.com/element-hq/element-web/issues/20586 (multi-word search in encrypted room fails)
  - https://github.com/element-hq/element-web/issues/33612 (partial words not found in E2EE rooms)
  - https://github.com/element-hq/element-web/issues/32038 (no i18n support for encrypted full-text search)
  - https://github.com/element-hq/element-web/issues/6923 (2018: no search results for Chinese)
  - https://github.com/element-hq/element-web/issues/7247 (case-insensitive user search fails for Russian names)
  - https://github.com/element-hq/synapse/issues/3116 (server search case-sensitive in non-English)
  - https://github.com/element-hq/synapse/issues/901 (Japanese/Chinese search not working on server)
  - https://github.com/element-hq/synapse/issues/20092 (server search matches whole words only)
  - https://github.com/element-hq/element-web/issues/4950 (Synapse drops words from searches)
- **Fabric relevance:** SQLite FTS5's `MATCH` has its own query language in
  which `column:term`, quotes, `NEAR`, `AND`/`OR`/`NOT`, `*` and `^` are
  special, so the Seshat failure would reproduce exactly with naive use.
- **Fabric invariant:** the user's text is tokenised by Fabric and each
  token is emitted as a quoted FTS5 string (doubling embedded quotes); no
  column filters or operators come from user input; the index uses a
  tokenizer that supports substring matching and CJK (the FTS5 `trigram`
  tokenizer, optionally alongside `unicode61 remove_diacritics 2` for
  word-level ranking), with case folding and diacritic folding; queries
  shorter than the trigram length fall back to a prefix scan.
- **Regression test:** queries `"foo bar"`, `https://example.org/x`,
  `a:b`, `NEAR`, `NOT`, `foo*`, `C++20`, `部屋` (in `この部屋は全文検索用のテスト`),
  `ПРИВЕТ` vs `привет`, `café` vs `cafe`, `test` vs `testing`, an emoji: each
  returns the expected messages without errors.

## SEARCH-04. Search results inconsistent with edits, redactions, retention and the timeline

- **Severity / frequency:** major (privacy for redactions), chronic
  (2019-2026). **ARCHITECTURAL** (index keyed and maintained with the event
  store).
- **Symptom:** after editing, search finds the old text, or says "~1 result"
  and renders none; Synapse keeps search vectors for redacted messages
  (redacted content remains findable); messages deleted by retention keep
  displaying; result counts disagree with displayed results and the user's
  own messages are missing; encrypted search results shown as unencrypted
  with a red shield; clicking an encrypted result did not render the local
  context.
- **Root causes:** index entries keyed by event and never updated for
  edits or deleted for redactions; results rendered through a different path
  from the timeline (no decryption/trust info); server-side count semantics
  (limit affects totals, synapse#8491).
- **Evidence:**
  - https://github.com/element-hq/element-meta/issues/354 (interaction of search with edited messages)
  - https://github.com/element-hq/synapse/issues/17118 (search broken after message edits)
  - https://github.com/element-hq/element-web/issues/32356 (Seshat: edited messages not rendered in results)
  - https://github.com/element-hq/synapse/issues/13122 (server keeps search vectors for redacted messages)
  - https://github.com/element-hq/element-web/issues/28799 (retention-deleted messages keep displaying)
  - https://github.com/element-hq/element-web/issues/31997 (wrong result count, own messages hidden)
  - https://github.com/element-hq/element-web/issues/32605 (own messages missing from DM search results)
  - https://github.com/element-hq/element-web/issues/11831 (encrypted results shown unencrypted with red shield)
  - https://github.com/element-hq/synapse/issues/8491 (search limit affects total result count)
- **Fabric invariant:** the index stores the current displayable text of
  each original event: an edit replaces the original's indexed text (latest
  valid edit wins); a redaction or retention purge deletes the index row and
  cached media in the same transaction; result rows are rendered by the
  normal timeline row renderer from the event store (with decryption and
  trust state); counts are computed from the local result set and labelled
  as estimates for server results.
- **Regression test:** nio sends "alpha", edits to "beta", sends "gamma",
  redacts "gamma": searching "alpha" finds nothing, "beta" finds the edited
  message (shown with its edit), "gamma" finds nothing (index row gone);
  Fabric's own messages appear in results; an encrypted result shows the same
  shield as in the timeline.

## SEARCH-05. Search UI races: keystrokes dropped, dialogs closing, stale results, crashes before sync

- **Severity / frequency:** major, recurrent (2020-2026). Local per screen;
  rule is architectural (sequenced queries, synchronous focus).
- **Symptom:** typing two keys quickly closes the quick switcher (the rest
  goes into the composer and is sent); search field drops 90% of keystrokes;
  cancelling a room search leaves the room list empty; closing search
  doesn't restore the timeline; searching rooms before sync completes
  crashes; ⌘K stops working.
- **Root causes:** asynchronous rendering changes (React 18 `createRoot`,
  element-web#28336) racing focus and key handling; results from earlier
  queries applied after later ones; search state not restored on cancel;
  results rendered assuming a fully synced client.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/28493 (typing two keys quickly closes spotlight)
  - https://github.com/element-hq/element-web/issues/28519 (dialog closes unless typing very slowly)
  - https://github.com/element-hq/element-web/issues/28530 (room search popup disappears typing fast)
  - https://github.com/element-hq/element-desktop/issues/2023 (contacts search closes when typing quickly)
  - https://github.com/element-hq/element-web/issues/29879 (search field drops most keystrokes)
  - https://github.com/element-hq/element-x-ios/issues/2040 (room list empty after cancelling search)
  - https://github.com/element-hq/element-web/issues/26105 (closing search doesn't change timeline view)
  - https://github.com/element-hq/element-web/issues/13498 (searching rooms before sync completes crashes)
  - https://github.com/element-hq/element-x-ios/issues/5504 (⌘K global search not working)
- **Fabric invariant:** search fields are native text fields whose content
  is never reset by results; each query carries a sequence number and only
  results for the current number are applied; opening a search panel makes
  its field first responder synchronously; cancel restores the exact prior
  list and scroll position; search works against whatever is local at any
  sync state.
- **Regression test:** open the quick switcher and post 20 keystrokes with
  no delay while the result provider injects random latency (0-200 ms): the
  field holds all 20 characters, results match the final query, nothing goes
  to the composer. Cancel: the room list is identical to before.

## SEARCH-06. Room and people search coverage depends on server windows or the user directory

- **Severity / frequency:** major, recurrent (2018-2025). **ARCHITECTURAL**
  (local index of all joined rooms and known people).
- **Symptom:** an obscure room doesn't appear in Element X room search, even
  after waiting; results are partial right after launch with no indication;
  filtering only searches the current space; group DMs can't be found by
  members other than the one in the name; user search doesn't show results
  the server returned, or can't find a user in a shared room; searching by
  exact user id fails or returns an internal error.
- **Root causes:** room search ran over the sliding-sync `all_rooms` window
  rather than a local list of all rooms (element-x-ios#3365, #1203); filters
  scoped to the selected space (element-web#16998); DM search on computed
  names only (element-web#22564); user directory server behaviour (prefix
  matching, user-id search, synapse#7588) not complemented locally.
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/3365 (rooms don't appear in room list search with SSS)
  - https://github.com/element-hq/element-x-ios/issues/1203 (filter should say results are incomplete)
  - https://github.com/element-hq/element-web/issues/16998 (filtering doesn't search all spaces)
  - https://github.com/element-hq/element-web/issues/22564 (group DMs not searchable by full membership)
  - https://github.com/element-hq/element-web/issues/17075 (user search doesn't show server results)
  - https://github.com/element-hq/element-web/issues/6599 (searching for users sometimes doesn't work)
  - https://github.com/element-hq/synapse/issues/7588 (user directory search fails for user IDs)
  - https://github.com/element-hq/element-android/issues/7911 (searching user IDs gives internal server error)
- **Fabric invariant:** the quick switcher and room filter search a local
  index of every joined, invited and left-but-known room (name, canonical
  alias, alt aliases, topic, DM members' display names and ids) across all
  spaces, available offline at launch; people search merges local members of
  shared rooms and DMs with server directory results; a syntactically valid
  user id always yields a result via profile lookup.
- **Regression test:** 500 rooms (including a 3-person DM named after one
  member); cold launch offline: searching an obscure room name and the
  non-named DM member finds both within one frame; with network, searching
  `@carol:localhost` (no shared room, directory disabled) still offers Carol.

## SEARCH-07. Search and filtering performance (per-keystroke cost, indexing CPU)

- **Severity / frequency:** major, recurrent (2016-2024). Local with
  budgets.
- **Symptom:** typing in the invite search freezes the UI; the room filter
  can freeze the whole app; room list filtering takes 4-5 s; Element X
  filtering takes 10 s with false results flashing; fuzzy search regressed
  startup; Seshat/Tantivy pegs 1-2 cores for 30 s at a time; space explore
  paginates and searches slowly; server inserts into the search table take
  30 s.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/813 (2016: invite search freezes UI)
  - https://github.com/element-hq/element-web/issues/3713 (invite dialog user search terrible on large account)
  - https://github.com/element-hq/element-web/issues/7926 (mashing text into room filter freezes app)
  - https://github.com/element-hq/element-web/issues/14750 (room list filtering painfully slow)
  - https://github.com/element-hq/element-web/issues/17153 (filtering slower: list regenerated per change)
  - https://github.com/element-hq/element-x-ios/issues/2994 (10 s to filter, false results)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/2427 (fuzzy search hurt startup)
  - https://github.com/element-hq/element-web/issues/32119 (Tantivy pegs CPU 100-200% for 30 s)
  - https://github.com/element-hq/element-web/issues/18927 (space explore paginates and searches slowly)
  - https://github.com/element-hq/synapse/issues/4219 (server: slow inserts into event_search)
- **Fabric invariant:** room filter and quick switcher queries run against
  an in-memory or FTS index off the main actor in under one frame for 5,000
  rooms; message search returns the first page in under 100 ms for 1M
  indexed events; index maintenance is incremental inside sync transactions
  (no periodic bulk merges in the foreground); FTS `optimize`/merge runs only
  when idle and on battery-aware schedules.
- **Regression test:** benchmark: 5,000 rooms, type a 10-character query one
  key at a time: p99 per-keystroke < 16 ms; 1M-event index: first page
  < 100 ms; sample CPU during a 10k-event sync: no indexing spike over the
  sync processing budget.

## SEARCH-08. Mixed local and server search semantics confuse and mislead

- **Severity / frequency:** major, chronic (2017-2025). Partly
  architectural (one search model).
- **Symptom:** E2E rooms still show a search button that silently returns
  nothing; the desktop app tells users to "use the desktop app" to search;
  server search errors leak access tokens into error dialogs; results from
  "all rooms" mix local and server results differently per room.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/4982 (E2E rooms have a search button that doesn't work)
  - https://github.com/element-hq/element-web/issues/23628 (desktop says to use the desktop app to search)
  - https://github.com/element-hq/element-web/issues/5666 (search unusable; error leaks access token)
  - https://github.com/element-hq/element-web/issues/5517 (most searches fail with CORS errors)
- **Fabric invariant:** one search model: local index first for all rooms
  (encrypted and unencrypted, as far as history is local), optionally
  extended by server `/search` for unencrypted rooms' unloaded history, with
  results merged, de-duplicated by event id and labelled by source; error
  messages never include request URLs or tokens.
- **Regression test:** search a term present in an encrypted room (local),
  an unencrypted room's unloaded history (server) and both; results are
  merged without duplicates and labelled; make `/search` fail: local
  results still shown with a non-leaking error note.

## SEARCH-09. Jumping from a search result to its context is unreliable

- **Severity / frequency:** major, chronic (2016-2024). **ARCHITECTURAL**
  (event-focused timelines over the same store and gap model).
- **Symptom:** the messages around a clicked result are not the adjacent
  messages; clicking the same result twice does nothing; the permalink lands
  2-3 pages away from the result; the timeline repeatedly jumps and never
  converges; on iOS tapping a result shows an empty screen; clicking an
  encrypted result refetches from the server instead of showing local
  context; messages missing from the room timeline still appear in search.
- **Root causes:** context loaded through a separate event-context path
  whose results were merged inconsistently with the live timeline;
  navigation keyed on URL changes; scroll restoration racing with image
  loads and pagination (MEDIA-01); timeline gaps not tracked so history the
  server still had was invisible in the room but found by search.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/963 (2016: wrong context events around a result)
  - https://github.com/element-hq/element-web/issues/955 (clicking the same result again does nothing)
  - https://github.com/element-hq/element-web/issues/27507 (permalinks from search land on the wrong place)
  - https://github.com/element-hq/element-web/issues/24222 (timeline repeatedly jumps, never converges)
  - https://github.com/element-hq/element-web/issues/15158 (scroll position keeps moving after clicking an old result)
  - https://github.com/element-hq/element-ios/issues/3461 (tapping a search result shows an empty screen)
  - https://github.com/element-hq/element-web/issues/21230 (encrypted result opens via server instead of local context)
  - https://github.com/element-hq/element-web/issues/7688 (messages missing from the room but found by search)
- **Fabric invariant:** opening a search result opens an event-focused
  timeline built from the local store around that event (back-filling via
  /context and /messages into the same gap-aware chunks), anchored on the
  event with its offset preserved through image loads; navigation is a
  typed destination, so repeated activation works; a result that exists in
  search but not in the timeline reveals a gap marker the user can fill.
- **Regression test:** search a message 5,000 events back in an encrypted
  room with images around it; open it: the target row is visible and
  highlighted within 1 s, the rows above and below are its true neighbours
  (nio order), and the anchor holds while images load; open it again from
  results: same result.

## SEARCH-10. Long-running searches without cancellation, progress or bounded error handling

- **Severity / frequency:** minor to major, recurrent (2015-2017 and
  ongoing as a class). Local.
- **Symptom:** searches take a long time with no feedback; a search can't
  be cancelled; cancelling produced an ugly CORS error modal; a search error
  dialog reappears several times a second in an unbreakable loop that even
  a reload doesn't fix; search errors leak the access token.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/498 (2015: cancellable search requests)
  - https://github.com/element-hq/element-web/issues/3414 (no visual feedback while searching)
  - https://github.com/element-hq/element-web/issues/4603 (cancelled search produces error modal)
  - https://github.com/element-hq/element-web/issues/3936 (search error leads to unbreakable loop)
  - https://github.com/element-hq/element-web/issues/5373 (search failure error leaks access token)
- **Fabric invariant:** each search is a cancellable task tied to its query
  (cancelled when the query changes or the panel closes); progress is shown
  for server searches and local back-fill; errors are shown inline once per
  query, never in a modal loop, and never contain URLs or tokens; pagination
  of results stops on error until the user retries.
- **Regression test:** make `/search` hang: the UI shows progress and the
  request is cancelled (connection reset at the proxy) when the query is
  cleared; make `/search` return 500 on pagination: one inline error, no
  retries without user action, no token in the message.

---

## Cross-references

- Index memory and disk budgets: MEM-06.
- Late-key decryption driving indexing: PERF-02.
- Keychain dependence (avoided by sharing the store key): DESKTOP-01.
- Tokenisation for non-Latin scripts and locale: I18N section.
