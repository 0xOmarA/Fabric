# What Slack's standard search does with several words or a sentence

Written 2026-11-17 for the lead, after the owner's words of 2026-11-16 ("slack is not just good in word search but also
in more than that") and his correction the same night ("I want the slack search, not whatever added stuff you think
of"). It covers Slack's standard search only, without Slack AI: what happens when a person types several words or a
whole sentence. Search by meaning and plain-language questions stay out (open choice O10, unchanged). Marks and short
source names as in `search-slack.md`.

## What Slack does

| Question | What Slack does | Mark and source |
|---|---|---|
| Must every word be present? | Yes, under newest first: "Recent search finds the messages that match all terms". Spaces are AND in the query language | **documented**, Eng: Search at Slack; Skill: slack-search ("Spaces act as AND") |
| Under "Most relevant"? | Slack's post says only that Relevant "relaxes the age constraint" and uses the Lucene score. One third-party test (2026-11-05, `search.messages`, `sort=score`, 120 hits for 12 two-word queries) found that of 72 hits it could inspect, 17 held every word, 32 some and 23 none; its authors name stemming, author names and thread context as possible causes and call the sample small | **documented** for the post's words; **inferred** for the partial matches, https://github.com/imbue-ai/datalib/issues/1605 |
| Very common words ("the", "what", "did") | No Slack source says whether they are dropped, required or weighed less | not found |
| Word order | Without quotes, the words may come in any order; in quotes, the exact phrase in order | **documented**, Help: Search ("marketing report"); **inferred** for "any order", https://cdoyle.me/how-to-search-in-slack/ |
| Closeness of the words in the ranking | Not stated. The Lucene score of a plain query does not reward closeness by itself; whether Slack's Solr setup adds a phrase boost is not documented. Close matches in one message collapse to one result: "When several matches are close together, only one is returned" | not found; **documented** for the collapse, API: search.messages |
| Word forms | Keyword search "supports stemming (e.g., 'plan' matches 'planning')" but not synonyms | **documented**, API: RTS guide |
| Spelling help | The web client sends `spell_correction: FUZZY_MATCH` and `query_refinement_suggestions_version: 1` with each message search; what the person sees is not documented | **inferred**, Trace: web client |
| A whole question typed | Without Slack AI, it is a query of its words like any other; with Slack AI Search on, a query starting with a question word or ending in "?" is answered by semantic retrieval (out of Fabric's scope, O10) | **documented**, API: RTS guide |

## Against the spec

What the spec already holds beyond one word, which matches what Slack does:
- Several words, all required, any order (Q1); a phrase in quotes, in order (Q3); `OR` (Q1, from Slack's API).
- Closeness as a ranking signal (R5): Fabric's own ordering choice from the bar's rule 3, which Slack does not document either way.
- Other forms of each word (M12), as Slack's stemming.
- Typing mistakes per word (T1 to T7), Fabric's form of Slack's undocumented fuzzy matching.
- Every word of a query is matched as written, common words included: nothing is dropped, which no Slack source contradicts.

What Slack may do that the spec lacks, kept as an open observation: under "Most relevant", list messages that hold only
some of the words. The only evidence is one small third-party test whose authors are unsure of the cause; Slack
documents nothing of it, and what it does document ("Recent search finds the messages that match all terms", spaces as
AND) says the opposite. Decided by the lead 2026-11-17: R3 stands, Fabric requires every word, and nothing is relaxed
without one measurement, now in the yardstick's notes (`search-yardstick.md`, "What would reopen R3"): the graded
questions whose right message is lost only because one word of the query is missing from it.

Nothing else is missing: every multi-word behaviour Slack documents is already a statement of the spec.
