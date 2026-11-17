# Spelling help: what finds the suggestion

Written 2026-11-17 for the lead (part A). The spec says what the person is shown when a word is misspelt (T1 to T9:
"Showing results for **search** instead of seach.", "Did you mean **search**?"); this designs what finds the suggestion,
for the analyser (`Sources/FabricSearch/Analysis`) and the search file as they are (`search-store-v3`: FTS5
`search_text` with column `t` of tokens and column `f` of field tokens, sealed pages). Statements are numbered SP1 to
SP12 so tests can cite them; each says where it comes from. Nothing here touches the store before its author agrees
(the last section).

## What Slack does

Slack documents nothing about spelling help. Its web client sends `spell_correction: FUZZY_MATCH` and
`query_refinement_suggestions_version: 1` with each message search (inferred, `search-slack.md` §2, the web-client
trace); what the person sees is not documented. Slack's keyword search does not do synonyms (documented, API: RTS guide).
So the rules below are the spec's own (the bar's rule 8, T1 to T9), and nothing in them contradicts what Slack
documents.

## Where the candidate words come from

- **SP1. Only this account's own words** (T2). The candidates are the written words of the account's index: the tokens of
  column `t` with no mark prefix (the store's contract: a word token has no prefix; every marked token starts with a
  control scalar U+0001 to U+0006), of 3 to 32 letters, holding no digit. Forms, accented spellings, parts, numbers,
  character pairs and field tokens are never candidates. A word nobody in the account wrote is never suggested.
- **SP2. Each with its count.** Each candidate carries the number of messages that hold it (FTS5's own document count
  for the term in column `t`), read through FTS5's `fts5vocab` module in `col` mode over `search_text`, which reads the
  index's term list and counts and stores nothing. The list never leaves the sealed file except in memory (V3).
- **SP3. Kept in memory, bounded.** On the first correction an account needs, the reader builds a lexicon from that
  table: words grouped by their length in scalars, each with its count. It keeps at most 300,000 words, the most
  frequent first (a hostile flood of one-off words falls below the cap; the measured corpus of a million messages holds
  70,096 distinct words of three letters or more in 604 KB, `search-engine-options.md` 3.4 on branch `search-engine-design`), so the lexicon stays under about
  25 MB. It is rebuilt off the main thread when the index's commit counter (`search_meta`) has moved since the last
  build and the last build is more than 60 seconds old; between builds counts may lag by at most that.

## How a misspelt word is recognised

- **SP4. Which words are looked at** (T1). A query word is a correction candidate only when it is 5 to 32 letters, holds
  no digit, is not a compound, a phrase, an excluded word (`-x`), a beginning (`x*`), a modifier value, Chinese, Japanese
  or Korean. Every other word is never corrected. A query that holds a quoted phrase or a filter anywhere is not
  corrected at all, in none of its words (T8, the lead 2026-11-17).
- **SP5. When** (T3 to T5). Correction runs only when the query as typed finds fewer than three messages; for a query
  that finds three or more, nothing is looked up.
- **SP6. Distance** (T1). The distance is the optimal-string-alignment edit distance over Unicode scalars of the folded
  word (insert, delete, replace, or swap two adjacent letters, each one edit; "throguh" is one edit from "through"). A
  word of 5 to 8 letters may be corrected to a word at distance 1; of 9 or more, at distance 1 or 2.
- **SP7. Which candidate.** Among the lexicon's words within that distance, the one in the most messages wins; then the
  smaller distance; then the earlier in code-point order, so the choice is the same every time. A word the lexicon
  holds itself, in at least as many messages as the best candidate, is never corrected.
- **SP8. Strong enough** (T4, T5, T9). When the query as typed finds nothing, the corrected query's results are shown
  under "Showing results for …" if the corrected query finds at least one message. When it finds one or two, "Did you
  mean …?" is offered only if the corrected query finds at least three times as many messages. (Corrected 2026-11-17:
  the first version weighed each word's message count; T4 and T5 weigh what the queries find, which is what the person
  sees, and the two agree for a query of one word.) A query the person chose to search as typed, through T4's link, is
  never corrected again (T9).
- **SP9. Several words.** Each word of the query is corrected on its own (SP4 to SP7); the corrected query is the query
  with every corrected word replaced and every other character kept, and SP8 judges it as a whole by what it finds.

## What it costs, and why it stays bounded

- **SP10. Counted work.** One correction compares the typed word only with lexicon words whose length is within the
  allowed distance of its own (one or two lengths either side), each comparison a banded distance that stops as soon as
  the distance passes the limit: at most (2 × limit + 1) × length cells. The work is counted (`CorrectionWork`:
  comparisons and cells) and capped at 200,000 comparisons per query; a query that reaches the cap gets no suggestion,
  never a slow one.
- **SP11. Hostile text.** A word longer than 32 letters is never corrected and never a candidate; the lexicon is capped
  (SP3); the analyser's own caps bound what reaches the index (`AnalysisLimits`); so a message built to flood the word
  list makes at most one-off words that the frequency cap drops.
- **SP12. Measured cost.** On the engine's million-message corpus, a scan by length with the bounded distance took
  0.6 to 23 ms per misspelt word (`search-engine-options.md` 3.4 on branch `search-engine-design`) with no comparison cap; with SP10's cap the worst case
  is 200,000 comparisons of at most 5 × 32 cells.

## Tests (named before building)

Pure, over a lexicon given in the test (`FabricSearchTests`, `SpellingCorrectionTests`):
- `transpositionIsOneEdit` (SP6): "throguh" → "through" at distance 1; fails if a swap counts as two.
- `distanceOneFromFiveToEightLetters`, `distanceTwoFromNineLetters` (SP6, T1): "seach" → "search"; "excepshions" →
  "exceptions"; "sech" (four letters) gets nothing; fails on a wrong bound.
- `neverCorrectsNumbersCompoundsDigitsPhrasesExclusionsBeginningsOrCJK` (SP4, T8).
- `mostFrequentWinsThenNearerThenCodePointOrder` (SP7): "conent" → "content" over "consent" when "content" is in more
  messages, and the reverse when it is not; fails if the order of the lexicon decides.
- `aWordTheIndexHoldsIsNotCorrectedAway` (SP7).
- `didYouMeanNeedsThreeTimesTheMessages` (SP8, T5) and `showingResultsForNeedsOneMessage` (SP8, SP9, T4, T9).
- `onlyUnmarkedWordsOfTheIndexAreCandidates` (SP1): forms, accented spellings, parts and pairs are left out.
- `comparisonsStopAtTheCapOnAHostileLexicon` (SP10, SP11): a lexicon of 1,000,000 words of one length; the work counter
  stops at 200,000 comparisons and no suggestion is made.
- `lexiconKeepsTheMostFrequentWordsAtItsCap` (SP3).

Against the search file (`AnalyzerSearchFileTests` style, once the store has SP2):
- `candidatesComeFromTheSealedIndexWithTheirCounts` (SP1, SP2): words written into `search_text` through the analyser
  come back from the vocabulary with their message counts; marked tokens and field tokens do not.
- `lexiconRebuildsAfterTheIndexMoves` (SP3), on the test clock.

## What it needs from the store's author (before anything touches the store)

1. On the reader's connection, a temporary `fts5vocab` table over `search_text` in `col` mode
   (`CREATE VIRTUAL TABLE temp.search_vocab USING fts5vocab(main, search_text, col)`): no schema step, nothing stored;
   with `temp_store = MEMORY`, as the sealed file already requires.
2. The index's commit counter readable by the reader (`search_meta`), to know when the lexicon is stale.
3. `SearchIndexReading.corrections(of:)` to return each correction with its message count and distance
   (`[SpellingCorrection]`), not bare words: SP8's "three times as many messages" needs the counts, and the window needs
   the distance to order its lines.
4. Agreement that a word token is exactly an unprefixed term of column `t` (true of the contract today), so the
   lexicon's filter stays one comparison per term.
