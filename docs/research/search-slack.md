# Slack's search, from public sources

Written 2026-11-16 for the search effort (part A). Its purpose is to say what Slack's search does, so that Fabric's
spec (`search-spec-proposal.md`) can be checked against it. It describes Slack and nothing else; what Fabric should do is
in the proposal.

Every statement carries one mark:

- **documented**: Slack says so itself, in its help centre, developer documentation, engineering blog, product blog,
  official skill files or status page. The link is given.
- **inferred**: Slack has not said it. It comes from a third-party test, a recorded network trace, a talk summary or
  my reading of several sources, and the link and its kind are given. Where sources disagree, both are named.

Requests made for this study carried nothing about Fabric or its owner. No Slack workspace was used; nothing here was
tested by us.

Main sources, cited below by their short names:

| Short name | What it is | Link |
|---|---|---|
| Help: Search | Slack Help Centre, "Search in Slack" | https://slack.com/help/articles/202528808-Search-in-Slack |
| Help: Preferences | Slack Help Centre, "Set your search preferences" | https://slack.com/help/articles/4402305240723-Set-your-search-preferences |
| Help: Find | Slack Help Centre, "Find information you need" | https://slack.com/help/articles/360058495714-Find-information-you-need |
| Help: Shortcuts | Slack Help Centre, "Slack keyboard shortcuts" | https://slack.com/help/articles/201374536-Slack-keyboard-shortcuts |
| Help: Files | Slack Help Centre, "Add files to Slack" | https://slack.com/help/articles/201330736-Add-files-to-Slack |
| Help: Free | Slack Help Centre, "Feature limitations on the free version of Slack" | https://slack.com/help/articles/7050776459923-Feature-limitations-on-the-free-version-of-Slack |
| Help: Enterprise search | Slack Help Centre, "Search across your applications with enterprise search" | https://slack.com/help/articles/38693462131219-Search-across-your-applications-with-enterprise-search |
| Blog: Haystack | Slack blog, "Shrinking the haystack", 2025-09-30 | https://slack.com/blog/productivity/shrinking-the-haystack-how-to-narrow-search-results-in-slack |
| Eng: Search at Slack | Slack Engineering, "Search at Slack", 2017-02-07 | https://slack.engineering/search-at-slack/ |
| Eng: Quick Switcher | Slack Engineering, "A faster, smarter Quick Switcher", 2016-01-25 | https://slack.engineering/a-faster-smarter-quick-switcher/ |
| Eng: Slack AI | Slack Engineering, "How we built Slack AI to be secure and private" | https://slack.engineering/how-we-built-slack-ai-to-be-secure-and-private/ |
| Eng: Enterprise search | Slack Engineering, "How we built enterprise search to be secure and private" | https://slack.engineering/how-we-built-enterprise-search-to-be-secure-and-private/ |
| Talk: 100B | Josh Wills and John Gallagher (Slack), "100 Billion Documents and Counting: Rebuilding Message Search at Slack" (slides) | https://www.slideshare.net/slideshow/100-billion-documents-and-counting-rebuilding-message-search-at-slack-josh-wills-john-gallagher-slack/121116445 |
| API: search.messages | Slack developer docs, legacy method | https://docs.slack.dev/reference/methods/search.messages |
| API: RTS method | Slack developer docs, `assistant.search.context` | https://docs.slack.dev/reference/methods/assistant.search.context |
| API: RTS guide | Slack developer docs, "Using the Real-time Search API" | https://docs.slack.dev/apis/web-api/real-time-search-api/ |
| API: MCP server | Slack developer docs, "Slack MCP server overview" | https://docs.slack.dev/ai/slack-mcp-server/ |
| API: MCP changelog | Slack developer changelog, 2026-02-17, "Announcing the Slack MCP server and Real-time Search API" | https://docs.slack.dev/changelog/2026/02/17/slack-mcp/ |
| Skill: slack-search | Slack's own skill file for LLM clients (slackapi organisation on GitHub) | https://github.com/slackapi/slack-skills-plugin/blob/main/skills/slack-search/SKILL.md |
| Test: operators | slack.green, a tested walkthrough of 22 searches, 2026-10-03 | https://slack.green/en/blog/slack-search-operators |
| Test: API latency | slack.green, `search.messages` tested | https://slack.green/en/blog/slack-search-messages-api |
| Trace: web client | A reverse-engineered trace of Slack's web client (an individual's gist, unofficial) | https://gist.github.com/sshh12/4cca8d6698be3c80e9232b68586b7924 |

## 1. The query language

### 1.1 Terms and how they combine

- Words separated by spaces must all be present: spaces are AND. **documented** (Skill: slack-search, "Spaces act as
  AND"; Eng: Search at Slack, Recent mode "returns messages that match all query terms").
- There is no `AND`, `OR`, `NOT` and no grouping with parentheses in the search field. **documented** (Skill:
  slack-search, "Boolean operators: `AND`, `OR`, `NOT` are not supported"; "you can't group terms with `()`").
- But the Real-time Search API accepts `OR` ("budget OR finance OR expenses") in both keyword and semantic mode.
  **documented** (API: RTS guide). The two Slack documents disagree; the API is the newer and the more specific one.
  Whether the desktop field accepts `OR` today is not documented.
- Repeating a modifier ORs its values: two `from:` filters find messages from either person. **documented** (Skill:
  slack-search).
- The RTS method also takes up to five `term_clauses`, "Search results returned will match every term clause specified
  (i.e., conjunctive normal form)", each clause an OR of words. **documented** (API: RTS method; its own example names
  the argument `keywords_clauses`, a slip in the page).

### 1.2 Phrases, exclusion, prefixes

| Syntax | Meaning | Mark and source |
|---|---|---|
| `"marketing report"` | the exact phrase; word order counts | **documented** (Help: Search). Word order tested: `"report marketing"` found nothing where `"marketing report"` found one. **inferred** (Test: operators) |
| `-report` | leave out results holding the word | **documented** (Help: Search) |
| `rep*` | words that begin with `rep` ("reply", "report"); needs at least three letters before `*` | **documented** (Help: Search: "an asterisk to a partial word with at least three characters"). `bu*` found nothing, `budg*` worked. **inferred** (Test: operators) |
| `-in:#channel`, `-from:@person` | leave out a conversation or a person | **documented** (Help: Search) |

There is no wildcard inside or at the start of a word, and no regular expression. **inferred** from the documented rule
("results that begin with those specific letters") and from the absence of any other form in every source.

### 1.3 Modifiers

All **documented** in Help: Search unless marked.

| Modifier | Meaning | Notes |
|---|---|---|
| `in:#channel`, `in:@person`, `in:<section>` | within a channel, a DM with that person, or a sidebar section | Help: Search: "a channel name, coworker(s) name, or section name". The API forms are `in:<#C123>` and `in:<@U123>` (Skill: slack-search). |
| `from:@person`, `from:me` | sent by that person | `from:me` tested. **inferred** (Test: operators) |
| `to:me`, `to:@person` | direct messages sent to you / to that person | **documented** (Blog: Haystack; Skill: slack-search) |
| `with:@person` | threads and DMs with that person | |
| `is:thread` | in threads | Tested: returned the reply and its parent. **inferred** (Test: operators) |
| `is:saved` | in your saved items (replaced `has:star`) | `has:star` is the older name (Blog: Haystack still lists it) |
| `is:dm` | in direct messages | **documented** (API: RTS method) |
| `has:pin` | pinned in a conversation | |
| `has::eyes:` | has that emoji reaction | |
| `hasmy::eyes:` | you reacted with that emoji | |
| `has:reaction` | has any reaction | **documented** (Blog: Haystack; API: RTS method) |
| `has:link`, `has:file` | holds a link, a file | **documented** (Skill: slack-search; API: RTS method) |
| `before:`, `after:`, `on:` | dates, `YYYY-MM-DD`; also `today`, `yesterday` | `before:` and `after:` exclude the date given; `on:` includes it. **inferred** (Test: operators: `after:2026-10-03` found nothing posted on the 3rd). Word dates **inferred** (same test) |
| `during:` | a month or a year (`during:august`, `during:2026`) | year **inferred** (Test: operators) |
| `creator:@person` | canvases (and lists) made by that person | |
| `type:` / `types:` | file kinds: `images`, `documents`, `pdfs`, `spreadsheets`, `presentations`, `canvases`, `lists`, `emails`, `audio`, `videos`; or extensions `type:pdf,pptx` | **documented** (Skill: slack-search; API: RTS method) |
| `threads:all`, `threads:replies` | include thread replies; only replies | **documented** (API: RTS method) |

Modifiers combine with each other and with words: `marketing report in:#team-marketing from:@Sara`. **documented**
(Help: Search).

### 1.4 What the query language does not have

None of these appear in any Slack source: proximity (`NEAR`, Gmail's `AROUND`), a field for the thread root or a
topic, a size filter, a "mentions me" filter separate from `to:me`, negated dates, or a way to search the inside of a
word. **inferred** (absence across all the sources above).

## 2. What a term matches

- **Whole words, plus stems.** Keyword search "supports stemming (e.g., 'plan' matches 'planning')" but "does not
  support synonyms (e.g., 'revenue' won't match 'profit')". **documented** (API: RTS guide). Tested: `budget` found
  "budgeting". **inferred** (Test: operators).
- **Never the inside of a word.** A prefix needs `*` and three letters; nothing matches a middle or an end. **inferred**
  from the documented wildcard rule and from users' complaints that "even a known substring of the message doesn't
  come up" (Hacker News, 2017, https://news.ycombinator.com/item?id=13599499). So Slack would not return "research"
  for `search`. That is exactly what the owner of this project reported as wrong in Fabric today.
- **Case.** Not tested in any source found. **inferred**: case does not matter, because Solr's standard analysers fold
  case and no complaint about case appears.
- **Accents, other Latin-script languages.** Not documented. Not found.
- **Phrases are fragile.** Slack's own blog says "Phrase searches can be hit-or-miss, because every word must appear in
  the messages and files containing them." **documented** (Blog: Haystack).
- **Symbols.** `C#` fails unless quoted, since `#` has meaning in the field. **inferred** (teratail answer,
  https://teratail.com/questions/273161). A hyphenated word can silently become an exclusion. **inferred** (third-party
  reading of the `-` rule, https://www.lilachbullock.com/how-to-search-in-slack/).
- **Japanese.** Slack segments Japanese into words, imperfectly: one 2022 report found it "a bit clumsy at splitting the
  search text into words" and advised quoting phrases (https://blog.serverworks.co.jp/2022/04/11/121522); a 2016 report
  found English words between Japanese characters not found (https://techracho.bpsinc.jp/chiba-junichi/2016_09_14/25576);
  a 2026 article says `報告` finds `進捗報告` and `報告書` (https://dime.jp/genre/2076076/). **inferred**. No Slack source
  describes CJK, Thai or right-to-left handling.
- **Typing mistakes.** Slack's web client sends `spell_correction: FUZZY_MATCH` and
  `query_refinement_suggestions_version: 1` with each message search. **inferred** (Trace: web client). Slack has not
  documented what correction it does or how it shows it.
- **Semantic matching.** On plans with "Slack AI Search", a query phrased as a question ("starts with a question word"
  or "ends with '?'") is answered by semantic retrieval under relevance order; newest-first order always uses keyword
  retrieval, "which can return a different set of matching messages". **documented** (API: RTS guide, API: RTS method).

## 3. Order

### 3.1 The choices

- Programs choose `sort` = `score` (relevance, the default) or `timestamp`, and `sort_dir` = `desc` or `asc`. So
  relevance, newest first and oldest first all exist. **documented** (API: search.messages; API: RTS method).
- In the desktop app, third-party guides name a sort menu with "Most relevant" (default) and "Most recent". **inferred**
  (https://slite.com/learn/how-to-search-in-slack and others). An "Oldest" choice in today's desktop window is not
  confirmed by any source; Slack's Android app tested "Most relevant, Newest, Oldest" in 2019
  (https://mspoweruser.com/slack-is-working-on-search-result-sorting-feature-for-its-android-app/). **inferred**.

### 3.2 What "most relevant" takes into account

From Eng: Search at Slack (2017), all **documented**:

- Two stages. Solr first ranks candidates "using a few features that are cheap for Solr to compute"; the application
  then re-ranks them with the full model.
- The features the model found most significant, in the post's words:
  1. "The age of the message"
  2. "The Lucene score of the message with respect to the query"
  3. "The searcher's affinity to the author of the message" (affinity: "the propensity of that user to read the
     other's messages")
  4. "The priority score of the searcher's DM channel with the message author"
  5. "The searcher's priority score for the channel the message appeared in"
  6. "Whether the message author is the same as the searcher"
  7. "Whether the message was pinned, starred or had emoji reactions"
  8. "The propensity of searchers to click on other messages from the channel the message appeared in"
  9. "Aspects of the content of the message, such as word count, presence of line breaks, emoji and formatting"
- Apart from the Lucene score, no meaning of the text was used.
- Training: clicks turned into pairs within one search (a click at position n compared with n−1 and n+1), with
  oversampling of clicks low on the list because "a result at position n is on average 30% more likely to be clicked
  than one at n+1". A linear SVM.
- Before learning to rank, "Relevant" was used about 17% of the time and did slightly worse than "Recent". After it,
  searches ending in a click rose 9%, and first-position clicks rose 27%.
- Why chat search differs from web search: each person sees a different set of documents, queries "are rarely
  repeated", and relevance changes with time; in exchange there is no spam, and Slack knows who reads whom.
- **Top Results**: three relevance results shown above the newest-first list; a relevance search runs in parallel with
  every newest-first search; simple rules (diversity, count) decide whether the module shows.

Later signals, **inferred** (Trace: web client): the client sends `recent_channels`, the open conversation
(`active_cid`) and the person's recent `in:` and `from:` filters with each search, for "context-aware ranking".

Slack says its ranking still uses "traditional machine learning (ML) models … like the ones that rank search results",
now chained with generative models. **documented** (Eng: Slack AI).

### 3.3 Ranking in the quick switcher (conversations and people)

From Eng: Quick Switcher (2016), all **documented**:

- Matching treats `-` and `_` as word breaks and prefers matches at the start of a part; separators may be left out;
  parts may be reordered ("devweb" finds `#devel-webapp`, "design team" finds `#team-design`); initials work ("dh"
  finds "Duretti Hirpa"); the fuzziness is a weighted graph search over letters.
- Order is boosted by **frecency**: for each query the person typed and where it led, up to ten visit times are kept;
  each visit scores 100 within 4 hours, 80 within a day, 60 within 3 days, 40 within a week, 20 within a month, 10
  within 90 days, 0 after; "Final score = Total Count * Score / Number of Timestamps recorded (up to 10)". The chosen
  item's ID also earns half that score for other queries.
- It opened in 7 ms at the median and drew results in 12 ms; the aim was one frame (16.67 ms).

## 4. The window

### 4.1 The field and what it suggests

- The field is at the top of the window. ⌘G starts a search; ⌘F searches the open channel or DM; in a browser a
  preference makes ⌘F start a Slack search instead of the browser's find. **documented** (Help: Search, Help: Shortcuts,
  Help: Preferences).
- Clicking the field offers recent searches; the clock icon shows and hides them. **documented** (Help: Search).
- While typing, a list of suggestions appears; choosing one opens it, Return shows all results. **documented** (Help:
  Search, without saying what the list holds). The web client asks for `search.autocomplete`, file suggestions,
  people and channel name matches, and a three-result preview "scoped to the current channel" (`search.inline`) as the
  person types. **inferred** (Trace: web client). Which rows appear, in what order and with what words: **not found**.
- Whether modifiers are offered while typing (for example `from:` completing a person): **not found** in a Slack
  source. Zulip and Discord document it (section 8).
- With Slack AI on, Slack "automatically add[s] relevant filters to your searches". **documented** (Help: Search).
- Added 2026-11-16 from the design captures (`.build/design-refs/slack/search/`, public images cited by number as
  DESIGN.md's rules allow): while typing, Slack's panel shows the query row first and selected, then channel and
  person matches, then "Recent messages" as cards with the match marked; under the input a row of quick-filter chips
  (in this channel, from me, includes me, has a link, threads only, more); and a column listing every filter with its
  syntax trailing (`from:`, `with:`, `in:`, `has:`, `is:`, `during:`, `type:`, `hasmy:`) (`search/008`, **inferred**,
  a third party's 2026 capture). With a conversation open, a "search in" that conversation row is offered
  (`search/013`, **documented**, Slack's video; `search/009`, **inferred**). After `from:` the panel lists people
  (`search/011`, **inferred**). Typed modifiers become chips inside the field (`search/010`, `search/016`,
  **inferred**). Recent searches show with their modifiers as chips, and the selected one offers edit and remove
  (`search/016`, **inferred**). How many rows of each kind Slack shows and how it orders them is still not seen.

### 4.2 The results page

- Result kinds: Messages, Files, People, Channels and Canvases, chosen in a sidebar of the search view on the desktop
  (mobile adds Workflows). **documented** (Help: Search). A 2025 Slack blog post still says "four tabs … messages, files,
  channels and people" (Blog: Haystack); the names and the layout change over time.
- "Filters" at the top of the search view. **documented** (Help: Search). The filters under the tabs: people (one or a
  few), a date range, and under "More filters" "hide apps and bots"; results "update instantly". **documented** (Blog:
  Haystack). A results page with "Exclude automations" on by default was observed in 2026, and messages posted by apps
  and workflows were hidden until it was turned off. **inferred** (Test: operators).
- An "only my channels" choice limits results to conversations the person belongs to. **documented** as an API
  parameter (Skill: slack-search, `only_my_channels`); as a window control it is **inferred** (third-party guides).
- The server returns the five strongest facets (people, conversations, dates) with each message page
  (`facets_result_count: 5`). **inferred** (Trace: web client). This is what lets the filter menus list likely values.
- Counts: one trace showed "9,551 results", paged 20 at a time. **inferred** (Trace: web client). The API returns
  `total` and page counts, and keeps only one of several close matches: "When several matches are close together, only
  one is returned". **documented** (API: search.messages).
- Matched words are marked. The API wraps them in U+E000 and U+E001. **documented** (API: search.messages). Snippets are
  cut server-side (`extract_len: 200`). **inferred** (Trace: web client).
- A thread reply is shown under its parent in the results. **inferred** (screenshot in Test: operators).
- With AI search answers, "any AI answers will appear at the top" of the results page. **documented** (Help: Enterprise
  search). Search answers are a Business+ and Enterprise+ feature. **documented** (Help: Free).

### 4.3 From a hit to its surroundings

- Programs get the messages around a hit on request: `context_messages` with `before` and `after`; "If the original
  message was part of a thread, the contextual messages will be limited to that thread only." **documented** (API: RTS
  method).
- In the window, choosing a result opens its conversation at that message. **inferred**: no fetched Slack page states
  it in words; Help: Find shows jumping to past messages.

### 4.4 Search inside one conversation

⌘F from a channel or DM searches that conversation; the same as `in:` with its name. **documented** (Help: Search,
Help: Shortcuts). Inside a canvas ⌘F finds text in the canvas instead. **documented** (Help: Shortcuts).

### 4.5 Keeping noise out

"Exclude certain channels" (Preferences > Advanced > Search options) removes chosen channels from every search, meant
for "channels that primarily include automated messages from apps, bots, or workflows". **documented** (Help:
Preferences).

## 5. What is searched, and plan limits

| Kind | What matches | Mark and source |
|---|---|---|
| Messages | text, in channels, DMs, group DMs and threads | **documented** (Help: Search) |
| Public channels the person has not joined | searched too; private ones and DMs only if a member | **inferred** (third-party guides; the `only_my_channels` parameter exists to turn it off) |
| Files | title, and "anywhere inside the document"; files from connected Drive or Dropbox shared in Slack are indexed with their contents | **documented** (Blog: Haystack). The RTS keyword mode leaves out "Non-text files (such as presentation files, image files, etc)" (API: RTS guide). One third-party post says contents are not indexed (https://www.askoro.dev/blog/slack-search-not-working-fix); Slack's own blog is the stronger source |
| Channels | name, description and topic | **documented** (Blog: Haystack) |
| People | names and profile details (email, role, title) | **documented** (Blog: Haystack; API: MCP server) |
| Canvases, lists | content; `creator:` | **documented** (Help: Search; API: RTS method) |
| Emoji reactions | as filters (`has:`), not as text | **documented** (Help: Search) |
| Other apps (Enterprise+) | federated, real time, permission-aware | **documented** (Help: Enterprise search; Eng: Enterprise search) |

Plan limits: on the Free plan, message and file history has "90-day access", and "Messages and files on the Free plan
will only be stored for one year". **documented** (Help: Free). Search answers need Business+ or Enterprise+;
enterprise search needs Enterprise+; semantic search needs a plan "that include[s] Slack AI Search". **documented**
(Help: Free; API: RTS guide).

Permissions: "Slack AI's search feature … will never surface any results to the user that standard search would not."
**documented** (Eng: Slack AI).

## 6. How Slack gets the data

- **Where the index lives.** On Slack's servers, in Solr, separate from the message store; queries hit the index.
  **documented** for Solr and Lucene (Eng: Search at Slack). The rebuild for "over 100 billion documents" moved to
  SolrCloud with an offline indexing pipeline, and the indexing code was transpiled from PHP to Java. **inferred** from
  the slides' summary (Talk: 100B).
- **Each person's corpus is small.** "The total size of the text corpus is large", but "each team's corpus is
  relatively small", which lets Slack spend more work ranking each message. **documented** (Eng: Search at Slack).
- **How fast a new message becomes findable.** "Search is not real-time." The newest messages may be missing, so read
  the channel for those. **documented** (Skill: slack-search). Measured: 15 to 31 seconds through `search.messages` and
  in the search field, 51 seconds in one try through `assistant.search.context`; new pins took a while to reach
  `has:pin`. **inferred** (Test: API latency; Test: operators). Indexing runs off the send path, through a job queue.
  **inferred** (secondary system-design write-ups, e.g. https://newsletter.systemdesign.one/p/messaging-architecture).
  On 2025-12-02 "some new messages didn't appear in search results" because indexing was slow. **documented** (Slack
  status page, https://slack-status.com/2025-12-02).
- **Edits and deletions.** **Not found**: no Slack source says how soon an edit or a deletion reaches the index.
- **No index on the device.** Every Slack client asks the server; there is no client-side message index in any
  source. **inferred**. Slack can do this because Slack holds every message in readable form. Fabric cannot (section 6
  of the proposal).

## 7. Search for programs and LLMs

### 7.1 The legacy method: `search.messages` (and `search.files`, `search.all`)

**documented** (API: search.messages).

- User token only, scope `search:read`; rate "Tier 2: 20+ per minute". Slack now says not to use it.
- Arguments: `query` (the same language as the field), `count` (default 20, at most 100), `page` (at most 100) or
  `cursor` (`*` first), `highlight`, `sort` (`score` or `timestamp`), `sort_dir`, `team_id`.
- Result: `messages.matches[]` with `channel` (id, name, private, shared…), `permalink`, `text`, `ts`, `user`,
  `username`, `team`, `type`; `total`; page counts. "With a user token, results reflect the search filters set in the
  Slack UI." Close matches are collapsed to one.

### 7.2 The Real-time Search API: `assistant.search.context`

**documented** (API: RTS method; API: RTS guide).

- Searches messages, files, channels and users. Bot tokens need an `action_token` from the message event that prompted
  the search, so a bot searches as the person who asked; user tokens do not.
- Arguments: `query`; `content_types` (`messages` default, `files`, `channels`, `users`); `channel_types`
  (`public_channel` default, `private_channel`, `mpim`, `im`, each needing its own scope); `before`, `after` (Unix
  times); `include_context_messages` (default false); `context_channel_id`; `include_bots`; `include_archived_channels`;
  `include_deleted_users`; `include_message_blocks`; `highlight`; `sort` (`score` default, `timestamp`); `sort_dir`;
  `limit` (default 20, at most 20); `cursor`; `term_clauses` (1 to 5, CNF); `modifiers`; `disable_semantic_search`.
- Filters go inside `query` in the field's language; ids are written `<#C…>` and `<@U…>`. Slack's advice: "The best way
  to use filters is to specify them explicitly" rather than hope they are inferred from a question; "strip any
  formatting from the search string".
- Result: `results.messages[]` with `author_name`, `author_user_id`, `channel_id`, `channel_name`, `message_ts`,
  `content`, `is_author_bot`, `permalink`, optional `blocks`, and `context_messages {before[], after[]}` (each with
  `text`, `user_id`, `ts`); `results.files[]` (title, type, dates, permalink, `content`); `results.channels[]` (name,
  topic, purpose, creator, permalink); `response_metadata.next_cursor`, empty at the end.
- Rate: about 10 requests a minute per workspace for most teams (bursts allowed, up to 400+ for large ones), plus 10 a
  minute per user; Slack asks for under 10 calls per user question.
- Rules for apps: results only include what the person can already see; "You must not store or copy any of the data
  retrieved from this API"; no training on it; cite with permalinks; render mentions as links; never show content to
  someone who could not see it in Slack. Called from a public channel it returns public results only; from a private
  conversation, that conversation plus public channels; from a Slack Connect channel, only that channel.
- Errors include `query_too_long`, `invalid_cursor`, `missing_scope` ("The requested channel types are not allowed by
  the provided scopes"), `context_channel_not_found`, `assistant_search_context_disabled` (temporary), `ratelimited`
  with `Retry-After`.

### 7.3 The Slack MCP server

- Hosted at `https://mcp.slack.com/mcp`, announced 2026-02-17 with the RTS API. Tools search messages and files ("filter
  by date, user, and content type"), users ("partial name matching", email, ID), channels (name and description),
  read channels and threads, and more. Search uses the RTS rate limits. **documented** (API: MCP server; API: MCP
  changelog).
- Tool names from Slack's own skill: `slack_search_public` (public channels, no consent needed) and
  `slack_search_public_and_private` (adds private channels and DMs, "Requires user consent"), `slack_search_channels`,
  `slack_search_users`, then `slack_read_thread`, `slack_read_channel` (with `oldest` and `latest`), `slack_read_file`.
  Parameters: `sort`, `sort_dir`, `content_types`, `only_my_channels`, `limit` (at most 20), `cursor`. **documented**
  (Skill: slack-search).
- `include_context` (default true) and `max_context_length` (longer context messages cut) on the search tools.
  **inferred** (third-party MCP catalogue, https://www.speakeasy.com/product/mcp-gateway/catalog/slack).
- Slack's advice to the LLM: start broad, then narrow; "Don't rely on a single search"; search the topic, then people,
  then channels; use keywords for exact content and questions for concepts; search is not real time, so read the
  channel for the latest messages. **documented** (Skill: slack-search).

## 8. Where another product does a part of search clearly better

Only cases with a public source.

| Product | What it does better | Source (all **documented** by the product) |
|---|---|---|
| Zulip | Offers search filters as you type; `near:<id>` opens the messages around one message, and every result leads to its topic "for full context"; the search's address is a permanent link that shows each viewer their own results; `dm-including:` finds every DM with a person, group or not (Slack users complain that group DMs are hard to find, section 9); `is:mentioned`, `mentions:`, `sender:me`; stemming and case folding stated in plain words | https://zulip.com/help/search-for-messages |
| Discord | Three sort choices in the window, Newest, Oldest and Most Relevant, where Slack's desktop shows two; `mentions:`; `has:` by media kind (link, embed, file, video, image, sound, sticker) | https://support.discord.com/hc/en-us/articles/115000468588-How-to-Use-Search-on-Discord (fetched through search results; the page refused a direct fetch) |
| Gmail | `OR` and `{ }`, grouping with `( )`, and `AROUND n` for words near each other, where Slack has no OR in the field and no proximity at all | https://support.google.com/mail/answer/7190 |
| Signal Desktop | Searches end-to-end encrypted messages on the device, with a word segmenter that follows the Unicode standard, folds case and accents and handles CJK, inside the app's own encrypted SQLite database (FTS5, `signal_tokenizer`). Slack never has to do this; Fabric does | https://github.com/signalapp/Signal-FTS5-Extension |

## 9. What people complain about in Slack's search (so Fabric does not copy it)

| Complaint | Source and mark |
|---|---|
| A known piece of a word or message does not find it; keyword tokenising misses substrings | Hacker News 2017, https://news.ycombinator.com/item?id=13599499 (**inferred**, user reports) |
| Results are noisy and hard to use at scale: "if you don't know who said something, it's impossible to find" | Hacker News 2018, https://news.ycombinator.com/item?id=18894356; 2022, https://news.ycombinator.com/item?id=31323227 (**inferred**) |
| Group DMs: you must remember exactly which group of people it was | StackShare thread, https://stackshare.io/posts/105201060199202898 (**inferred**) |
| Phrases are "hit-or-miss" | Slack's own blog (**documented**, Blog: Haystack) |
| Bots and workflows flood results, so Slack added "hide apps and bots"/"Exclude automations" and per-person channel exclusion; with the filter on by default, people miss app messages they are looking for | Help: Preferences (**documented**); Test: operators and a Zapier community thread, https://community.zapier.com/how-do-i-3/how-do-i-find-a-slack-message-posted-by-a-workflow-builder-automation-when-using-the-find-message-action-37767 (**inferred**) |
| A new message is not findable for half a minute; on bad days not at all | Test: API latency (**inferred**); Slack status 2025-12-02 (**documented**) |
| Japanese segmentation misses words; English inside Japanese text not found | Section 2 (**inferred**) |
| `before:` and `after:` leave out the date typed, which surprises people | Test: operators (**inferred**) |
| Symbols (`#`, `-`) change the meaning of a query unless quoted | Section 2 (**inferred**) |
| Free plan hides history older than 90 days from search | Help: Free (**documented**) |
| The two sort orders return different messages, not the same ones reordered, once semantic search is on | API: RTS guide (**documented**). A person who switches to "newest" may lose the hit they saw |

## 10. What I could not find a source for

- How many suggestion rows of each kind Slack shows while typing and how it orders them (what the panel holds is now
  seen in the design captures, 4.1).
- Whether today's desktop sort menu offers "Oldest"; the exact sort words.
- How Slack handles case, accents, numbers, code identifiers (`snake_case`, `PR-1234`), links and emoji written in text.
- Whether the desktop field accepts `OR` (the API does, the skill file says no).
- What Slack's typo correction does and how the window shows it.
- How soon an edit or a deletion is reflected in search.
- How a hit is drawn in today's window (lines, truncation, what surrounds it) beyond the matched words being marked and
  replies sitting under their parent.
- Any Slack statement on CJK, Thai or right-to-left search.
- Any ranking description newer than 2017 apart from the trace's context fields.
