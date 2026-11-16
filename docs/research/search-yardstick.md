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
  2026-11-16; dates are read in UTC.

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
- 13 hard rules (each names its statements): `wholeWordsOnly` (M9, M12, M17, R3), `wholeWordAboveInsideWord`,
  `singleLetterIsNotEverything` (M17, M24), `phraseOnlyPhrase` (Q3), `excludedNeverAppears` (Q2), `filterNeverLeaks`,
  `forbiddenNeverReturned`, `removedNeverFound` (P5), `marksAreWhatMatched` (S17), `pagingExactlyOnce`,
  `sortsListTheSameMessagesInTimeOrder` (R2), `sameQuerySameAnswer` (R9), `bestOfAllMatches` (R11).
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

## What today's search does, in the owner's terms

- His first report is reproduced: for `search` the first result says "research" and the message that is the answer is
  63rd. Words of three letters or more match inside other words everywhere (4,029 results hold a searched word only
  inside another word; 313 results the truth forbids).
- His second report ("it matches if a letter is there") is the same fault with short words. The first five results
  for `art` say "part" (three times) and "quarter" (twice); for `act` "impact" (twice), "refactor", "contact" and the
  Spanish "facturas"; for `age` "page" (twice), "message", "outage", "storage"; for `search` "research" and
  "researchers" five times out of five. A query of one letter or digit keeps M24 today: one- and two-letter terms match
  whole words only.
- There is no order but newest first: success at 1 is 10% overall, nDCG 0.40 against the truth's 1.00. Old answers,
  answers in a rarely opened conversation and the year-old best match under 600 newer weak ones (R11) are never first.
- No modifier works: `from:`, `in:`, dates, `has:`, `is:`, `-word` are searched as text, so all 76 filter questions
  return nothing (0 of 76 exact sets; the filter and exclusion rules hold only because nothing comes back).
- `*` is text, so `kuber*` finds nothing; a quoted phrase matches as text, so `"escalation path"` also finds
  "escalation paths"; the row marks the typed text inside other words and leaves other forms and phrases unmarked.
- What holds today: one letter, deleted and edited-away words, paging, the same answer twice, newest-first recency
  (R6), the tie pair of R9 by time, R10.1; and today's first page costs no more work at 100,000 than at 10,000 for
  every question.

## What the spec's starting weights do (R10)

`StartingWeightsEngine` scores every match with R10's weights over the yardstick's own reading of words, knowing nothing
of the pairs. It keeps every order pair of the question book (R4 to R9 and R10's four worked pairs), which proves the
pairs follow from the spec and not only from the book. It reaches nDCG 0.94 and success at 1 0.88. Where it loses is
where tuning starts:

- `oldAnswer` (success 0 of 8): a 600-day-old answer with the words side by side scores 10 + 6 − 9.2 = 6.8; a message of
  yesterday with the words far apart scores 10 − 1 = 9. The age penalty (up to 10) outweighs closeness (6).
- `rarelyOpened` (success 0 of 8): the answer in a conversation never opened loses to a newer message in a used one
  with the words within eight in the other order (use +3 and age beat adjacency).
- `misspelling` and `identifier` lose because the reference has no typing-mistake correction (T4) and no compound reading
  (M2); those are reading features, not weights.

## What the yardstick does not judge yet

- Typing mistakes beyond the grades of T3 and T4 (T1's edit distances, T5's "Did you mean", T7 for names).
- Emoji with skin tones and shortcodes (M6), a mention pill matched by its user ID (M5), formatting (M7), camelCase
  parts (M2, O7), letters and digits joined (M10) beyond one question, Korean (M22), Thai (M23), the language of a
  message (M13).
- `OR` (Q1), repeated modifiers (Q5), display names as modifier values (Q10), `mentions:`, `type:`, `has:video`,
  `has:audio`, `has:poll`, `has:location`, `hasmy:`; dates in the Mac's time zone (the corpus is UTC; Q12 says local).
- Coverage and its words (C1 to C9), suggestions and the window (S), programs (rule 7), privacy (V), conversations and
  people (R12).
- `pageRequests` and `matchesScored`: the protocol carries them; today's `SearchPageWork` on `develop` has neither, so
  today's search reports 0.



Bound in `TodaysSearchTests.knownFailures` to these names, each with what a person sees: `wholeWordsOnly`,
`wholeWordAboveInsideWord`, `forbiddenNeverReturned`, `phraseOnlyPhrase`, `marksAreWhatMatched`,
`sortsListTheSameMessagesInTimeOrder`, `bestOfAllMatches`, and the order statements `R4`, `R5`, `R7`, `R8`, `R9`,
`R10.2`, `R10.3`, `R10.4`. The first engine that keeps one makes its mark fail ("known issue was not recorded"); remove
the mark then.

