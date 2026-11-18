# The search yardstick

Written 2026-11-16 for the search effort (part E). The yardstick is how every change to search is measured: a
generated company's chat, questions whose right answers are known by construction, hard rules no score can buy back,
the spec's order rules as pairs, and the first page's counted work at each size. It judges by the statements of
`docs/research/search-spec-proposal.md` (cited by id). The figures below are today's search on `develop`, measured on the
10,000-message corpus; the tables are written by `TodaysSearchTests/writeTheBaselineReport` and copied here as it wrote
them.

## Where it is and how to run it

- `Sources/FabricTestSearchQuality` (test support; Swift and Foundation only, no production code): the corpus
  generator, the questions, the protocol, the measures, the hard rules and the report. A prototype adopts the protocol
  with `import FabricTestSearchQuality` alone.
- `Tests/FabricSearchQualityTests`: the corpus's own checks, today's search behind the protocol (`TodaysSearch`), the
  truth (`TruthEngine`), the spec's starting weights (`StartingWeightsEngine`), the deliberately worse engines
  (`WorseEngine`) and the tests that judge them. It is a unit target: `scripts/test.sh unit` runs it on the 10,000
  corpus.
- Run it alone: `scripts/test-target.sh FabricSearchQualityTests --scratch-path .build/b` (through the limiter).
- The larger corpora: `FABRIC_SEARCH_YARDSTICK_SIZES=100k` (the lead's check) or `1m` (on request) before the same
  command runs `LargerCorpusTests`: the truth at that size, and today's first page's work there against 10,000.
- The report: `FABRIC_SEARCH_YARDSTICK_REPORT=<file>` before the same command with
  `-- --filter writeTheBaselineReport` writes the tables of this document to `<file>`.
- In code: `let corpus = try CorpusGenerator.make(size: .small)` (`.medium` 100,000, `.large` 1,000,000, or
  `make(messageCount:seed:)`); `let run = try await YardstickRun.measure(engine, on: corpus)`; then `run.scores()`,
  `run.scoresByClass()`, `run.violations(of: .wholeWordsOnly)`, `run.orderViolations(of: "R4")`,
  `YardstickReport.markdown(run, title:)`. Nothing is written to disk: a corpus is a value in memory, generated in
  seconds (costs below).

## The protocol

`SearchEngineUnderTest.page(_: YardstickRequest) async throws -> YardstickPage`. The names are the yardstick's own so a
test can import `FabricSearch` beside it.

- `YardstickRequest`: the query text as typed (modifiers included), a `YardstickOrder` (`.relevant`, `.newest`,
  `.oldest`), and the `YardstickCursor` of the page before (nil for the first).
- `YardstickPage`: `YardstickHit`s in the engine's order (a message id and its marks, `MarkedRange`s in UTF-16 units of
  the message's text), the next cursor, and a `CountedWork`: `examined`, `steps`, `pageRequests` (the pager's reads,
  which statement steps do not see), `matchesScored`. Each engine counts in its own units, the same way at every size.
- An engine is built from a `Corpus` by its own code. A message carries every fact a filter runs on as data: sender,
  conversation (its kind says direct or not; `corpus.isDirect`), time, thread (`threadRoot`, `replyCount`,
  `isInThread`), attachments with their kind (image, video, audio, document), links, mentions, reactions, pinned, and
  its history (deleted, or edited with its earlier words, which nothing may find). The corpus's `now` is the end of
  2026-11-16; dates are local days of the viewer's time zone, `corpus.clock` (Europe/Berlin).

## The corpus

From a seed (default 20261116), never from real data. 160 invented people (two "Daniel Kim"s; Sara and Sarah Lopez, Jon
and John Berg, Mohammed and Muhammad Haddad, Li Wei and Wei Li, Ana and Anna Costa; one person nobody exchanges messages
with), about 46 channels (some with look-alike names: `eng-backend` and `eng-backend-alerts`), 8 private groups, about
50 direct and group conversations; six office channels write mostly German, French, Spanish, Arabic, Chinese or
Japanese. Two years of filler from about 90 English templates and a dozen per other language, words drawn on Zipf's
law; threads (about 15%), quotes, files and images, reactions, pins, links, mentions, emoji, PR and ticket numbers,
paths, snake_case; typing mistakes in about 2% of longer words; edits and deletions; real words that hold searched
words inside them ("research", "report", "design", "start", "message", "blocked"). "trello" is in about one filler
message in ten, every one older than a year; "the" is in about 62%.

The planted messages (the answers and their traps) are the same at every size and seed; ids are stable (`p<question>-<n>`
planted, `f<n>` filler). Each question owns its words: no filler holds them (`CorpusTests` checks it).

How grades are set (by construction, following the spec): the answer holds every word whole, close and in order, in a
conversation the viewer uses; "about" holds them more weakly (older, scattered, reversed, used less); "mentions" in
passing or in another form; a word only inside a longer word or only at its beginning (M9, M12), a different identifier
(M10), a message outside a filter or without the phrase (Q2, Q3), the corrected spelling when the typed one finds
something (T3), deleted or edited-away words (P5) are forbidden. A planted message of another question that holds a
question's words is graded by the yardstick's reading (`ReferenceText`).

## The measures and rules

- Per class and overall: success at 1, precision at 5, nDCG at 10 (gains 7, 3, 1), mean reciprocal rank of the answer
  within ten; for filter questions, whether the returned set is exactly the right set.
- 29 hard rules (each names its statements): `wholeWordsOnly` (M9, M12, M17, R3), `wholeWordAboveInsideWord`,
  `singleLetterIsNotEverything` (M17, M24), `phraseOnlyPhrase` (Q3), `excludedNeverAppears` (Q2), `filterNeverLeaks`,
  `forbiddenNeverReturned`, `removedNeverFound` (P5), `marksAreWhatMatched` (S17), `pagingExactlyOnce`,
  `sortsListTheSameMessages`, `newestIsNewestFirst` and `oldestIsOldestFirst` (R2, one cause each),
  `sameQuerySameAnswer` (R9), `bestOfAllMatches` (R11), and for typing mistakes `correctsWhenNothingIsFound` (T4),
  `typedFormIsNotMixedWithCorrections` (T3, T5), `correctionsStayInBounds` (T1, T2) and `termsBeyondBoundsMatchAsTyped`
  (T1), for mentions `mentionPillsMatchTheirPerson` (M5) and `mentionsFindEveryMention` (`mentions:`), and for combining
  clauses `orListsEitherSide` (Q1), `repeatedModifiersCombine` (Q5) and `repeatedClausesCountOnce` (Q8), and for dates
  `datesAreReadInTheViewersTimeZone` (Q12), and for coverage `nothingUnheldIsListed` (C1, C3),
  `coverageNamesEveryIncompleteConversation` (C4, C5), `coverageCountsAreExact` (C4) and `coverageDateIsTheOldestHeld` (C6).
- Every run also records the graded questions lost only because one word of the query is missing from the right
  message (R3 stands; this is the figure that would reopen it, decided 2026-11-17 with the spec's author). By
  construction every answer holds every query word, except where `OR` or a typing mistake is the point (those classes
  are left out), so it reads 0 on this corpus whatever the engine; it will count only when questions are written whose
  answer lacks one of the typed words.
- Order (R4 to R9, R10's four worked pairs): pair questions whose two messages differ in the named signal only; the
  second is 15 to 30 minutes newer where the statement is not about time, so an engine ordering by time breaks it.
  `StartingWeightsTests` proves every pair follows from R10's own weights, not only from the book.
- Known failures of today's search are bound to the rule's name in `TodaysSearchTests.knownFailures`, with what a person
  sees; the first engine that keeps the rule makes the mark fail ("known issue was not recorded") and the mark goes.



Measured 2026-11-16 on this Mac (debug build, the machine's load between 56 and 99 on 16 processors, so wall times
are high; processor times are `/usr/bin/time` around `scripts/test-target.sh`).

| Run | When | Wall | Processor | Peak memory |
|---|---|---|---|---|
| The whole target on the 10,000 corpus (20 tests, 6 suites) | every `unit` run | 21 s of tests, 30 s with start-up | 45 s user | 461 MB |
| `FABRIC_SEARCH_YARDSTICK_SIZES=100k`: the truth at 100,000, today's first page at 10,000 and 100,000 | the lead's check | 68 s | 37 s user | 457 MB |
| `FABRIC_SEARCH_YARDSTICK_SIZES=1m`: the truth at 1,000,000 | on request | 76 s for the corpus test | 139 s user with what follows | 751 MB |
| `1m`: today's first page at 1,000,000 | on request | not measured: writing today's store of a million documents was stopped by the runner's 240 s stall guard as starved (load 95) | | |

- Generating a corpus: 10,000 messages in about 3 s, 100,000 in about 6 s, 1,000,000 in about 70 s (debug, under load).
  A million messages take about 300 MB in memory, so the corpus is generated whole; nothing is cached on disk.
- The everyday part stays under a minute because the deliberately worse engines run on the planted messages alone
  (every trap is planted) and each engine's lists are made once per question.

## What the yardstick does not judge yet

- Typing mistakes: T6, T7 and the window's "Showing results for" and "Did you mean" lines (T1 to T5 are judged since
  2026-11-17, below).
- Emoji with skin tones and shortcodes (M6), formatting (M7), camelCase
  parts (M2, O7), letters and digits joined (M10) beyond one question, Korean (M22), Thai (M23), the language of a
  message (M13).
- Display names as modifier values (Q10), `type:`, `has:video`,
  `has:audio`, `has:poll`, `has:location`, `hasmy:`; `today` and month names in dates (Q12).
- Coverage's words in the window (4.2), C2's server search, C7 to C9, suggestions and the window (S), programs (rule 7),
  privacy (V), conversations and
  people (R12).
- `pageRequests` and `matchesScored`: the protocol carries them; today's `SearchPageWork` on `develop` has neither, so
  today's search reports 0.

## What would reopen R3 (every word required)

Decided by the lead 2026-11-17: Fabric requires every word of a query (R3), as Slack documents for its search. One
third-party sample suggests Slack's "most relevant" sort also lists messages holding only some of the words
(`search-slack-sentences.md`). The one measurement that would reopen R3: over the graded questions of several words,
how many have their right message lost only because one word of the query is missing from it (the message holds every
other word). Until that number is measured and shown to the lead, nothing is relaxed. Measured in every run since 2026-11-17 (`YardstickRun.lostToOneMissingWord`, the
report's line under "In plain words"): 0 of 292 graded questions for today's search and for the starting weights. By
construction every answer of this corpus holds every query word except where `OR` or a typing mistake is the point
(those classes are left out), so the figure counts only once questions are written whose answer lacks a typed word.

## Typing mistakes (rule 8)

Added 2026-11-17, after every earlier question (their ids stay). With the 14 misspelling questions of the first hand-in
(T3 and T4), 29 questions:

| Class | Questions | What it holds | Judged by |
|---|---|---|---|
| `typoWithinBounds` | 10 | one edit of each kind (added, removed, replaced, swapped) in five to eight letters, two edits from nine; the typed form is written nowhere | scores; `correctsWhenNothingIsFound` (T4) |
| `typoBeyondBounds` | 11 | T1's exclusions: four letters, two edits in six, three in nine, a number, a compound, a word with a digit, a phrase, an excluded term, a prefix, Japanese, a modifier's value | `correctionsStayInBounds`, `termsBeyondBoundsMatchAsTyped` (T1) |
| `typoInventedCorrection` | 2 | the only correction is a word held only by a deleted message or by an edit's earlier words | `correctionsStayInBounds` (T2) |
| `typoFoundRarely` | 3 | the typed mistake once, its correction four times | scores; `typedFormIsNotMixedWithCorrections` (T5) |

Today's search (with the matching fix) on them: `correctsWhenNothingIsFound` 16 questions (nothing is ever corrected:
`calender`, `gazeebo`, `camelion` find nothing; the one of 17 that passes is `compas`, found as the beginning of
"compass", not by correction), `correctionsStayInBounds` 1 (`pool_drain_timeou` finds `pool_drain_timeout` as a word
beginning), `termsBeyondBoundsMatchAsTyped` 2 (`kayak -paddel` finds nothing, because `-word` is text),
`typedFormIsNotMixedWithCorrections` 0. Success at 1 on `typoWithinBounds` is 0.10, on `typoFoundRarely` 1.00. Not
judged: T6 (the rank of corrected matches when mixed, which T3 forbids anyway), T7 (names of conversations and people;
the protocol searches messages), and the window's "Showing results for" and "Did you mean" lines.

## Mentions (M5, `mentions:`)

Added 2026-11-17 after the typing mistakes. A person has a user ID (`Person.userID`, `@handle:fabric.example`); a
message carries its pills (`Message.mentions`) and `@room` (`Message.mentionsEveryone`) as data. Ten questions:

| Class | Questions | What it holds | Judged by |
|---|---|---|---|
| `mentionByUserID` | 4 | a pill searched by its person's local part (`jberg`, `dkim2`), `@weili`, or the full ID `@slopez:fabric.example`; the same text pilling the look-alike is outside | scores; `mentionPillsMatchTheirPerson` (M5) |
| `mentionsFilter` | 4 | `codename mentions:@handle`: the person's pill alone or with another is in; the look-alike's pill with the same shown name, the name written without a pill, no mention are out | exact sets, `filterNeverLeaks`, `mentionsFindEveryMention` |
| `mentionsMe` | 2 | `codename mentions:me`: the viewer's pill, `@room`, the viewer's name as a word are in (the highlight Fabric already decides, owner decision 17); "Robinson" and another person's pill are out | the same |

The mention questions' grades are written by hand; `theMentionModifiersAdmitWhatTheirQuestionsWereWrittenFor` checks the
modifiers' rule against them (dropping `@room` from `mentions:me` fails it). Today's search: `mentionPillsMatchTheirPerson`
fails all 4 questions (a pill is only the name it shows); `mentionsFindEveryMention` misses 14 messages in 6 questions
(`mentions:` is text, so it finds nothing). Not judged: the shown name at the time of indexing after a rename (M5), and
`mentions:` with a display name (Q10).

## `OR` and how clauses combine (Q1, Q5, Q8)

Added 2026-11-17 after mentions, ten questions (`orQuery`), grades written by hand, judged as exact sets: `a OR b`,
`a OR b c` (`OR` binds tighter than spaces), `c a OR b`, a chain of three, a phrase `OR` a word, a lowercase `or` as a
word, `from:` twice (either), `in:` twice (either), `has:link has:file` (both), a word twice. Today's search:
`orListsEitherSide` 12 messages missed (an uppercase OR is a word that must be in the message), `repeatedModifiersCombine`
5 (modifiers are text), `repeatedClausesCountOnce` kept. Worse engines `orAsWord` and `firstValueOnly` break the first
two.

## Dates in the viewer's time zone (Q12)

Since 2026-11-17 the corpus's viewer lives in Europe/Berlin (`Corpus.clock`, a `ViewerClock`): every planted time is a
local wall time, and every date modifier (`before:`, `after:`, `on:`, `during:`) reads local days, from local midnight
to midnight, as Q12 says. An engine reads dates with `corpus.clock`, never in UTC. Berlin changes to summer time on
2025-03-30 (a day of 23 hours) and back on 2025-10-26 (25 hours); five questions (`timeZoneDates`, grades written by
hand, checked against the date rule by `CorpusTests`) place messages on both sides of local midnights that UTC puts on
the other side: `on:` both changing days, `before:` the spring change, `after:` the day before the autumn change,
`during:2025-10` from its first local half-hour to the next month's. Rule `datesAreReadInTheViewersTimeZone`; worse
engine `datesInUTC` breaks it and `filterNeverLeaks`. Today's search reads no dates at all (they are text), so it
misses every message of the five.

## Coverage (C1 to C6)

Added 2026-11-17. A message carries `availability` (`.onThisMac`, `.notDownloaded`, `.waitingForKeys`,
`.neverReadable`) and a conversation `isEncrypted`; an engine indexes only `.onThisMac`. Older history of `exec-staff`
and `interview-loop` is not downloaded, three in ten messages of `security-response` and `offsite-planning` wait for
keys, three in ten of `launch-war-room` will never be readable. A page carries `coverage`: one `YardstickCoverage` per
conversation of the scope not held whole (searched back to, waiting for keys, never readable). Five questions
(`coverage`): an answer only in history not downloaded, only waiting for keys, only never readable (each with a held
match elsewhere), and two scoped with `in:` (one complete conversation, one with older history missing). Rules
`nothingUnheldIsListed` (kept today), `coverageNamesEveryIncompleteConversation` (today 9: `in:` is text, so a scoped
search reports the whole account's), `coverageCountsAreExact` (today 3: never-readable counted as waiting),
`coverageDateIsTheOldestHeld` (today 7: no date). Worse engines `listsUnheld`, `coverageSilent`, `coverageVague` break
them. The note's words (section 4.2) are the window's to judge.

 (the lead's question of 2026-11-17)

`sortsListTheSameMessagesInTimeOrder` held two causes. On today's search with the fix its 223 violations were 163 "Oldest
is not oldest first" (the Oldest list is exactly the Newest list: there is no Oldest sort) and 60 "Newest is not newest
first" (Newest lists whole words first, then the rest, each newest first: the interim order); none was a sort listing
another set. The rule is now three: `sortsListTheSameMessages` (kept today, no mark), `newestIsNewestFirst` (60, the
interim order) and `oldestIsOldestFirst` (164 with the typing questions, no Oldest sort), one cause each.



With the matching fix, bound in `TodaysSearchTests.knownFailures` to these names, one cause each, with what a person
sees: `wholeWordsOnly`, `forbiddenNeverReturned`, `marksAreWhatMatched`, `newestIsNewestFirst`, `oldestIsOldestFirst`,
`correctsWhenNothingIsFound`, `correctionsStayInBounds`, `termsBeyondBoundsMatchAsTyped`, `mentionPillsMatchTheirPerson`,
`mentionsFindEveryMention`, `orListsEitherSide`, `repeatedModifiersCombine`, `datesAreReadInTheViewersTimeZone`, `coverageNamesEveryIncompleteConversation`, `coverageCountsAreExact`,
`coverageDateIsTheOldestHeld`, and the order statements `R4`,
`R5`, `R7`, `R8`, `R9`, `R10.1`, `R10.3`, `R10.4`. The fix removed the marks of `wholeWordAboveInsideWord`,
`phraseOnlyPhrase`, `bestOfAllMatches` and `R10.2` and added `R10.1`.

