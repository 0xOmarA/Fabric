# Word forms from Apple's Natural Language framework: which languages, and what it returns

Apple’s Natural Language framework supplies lemmas for supported languages. Query availability at runtime. Preserve the original word when no lemma is available.

## What this means for the engine

1. **Six languages get word forms from the system with no package:** English, German, French, Spanish, Italian,
   Turkish. They are the languages of most company chat outside Asia, but not Portuguese, Dutch, Russian, the
   Scandinavian languages or Polish.
2. **Other languages need a package or go without.** M14 already says they match whole words only. If the lead wants
   more, the established choice is the Snowball stemmers (BSD licence), which cover Portuguese, Dutch, Russian, Swedish,
   Norwegian, Danish, Finnish, Romanian, Hungarian and more. They are stemmers, not lemmatisers: they cut endings, so
   they also join some derived words, which M12 forbids. A package must pass `docs/DEPENDENCIES.md`'s gates. My view:
   ship with the system's six, keep M14 for the rest, and decide on a stemmer only if the yardstick shows a language
   the owner's company uses losing matches.
3. **Index the word as written and its form, and match "either as written or its form" on both sides** (finding 4).
   Never replace the word by its form.
4. **Absent means "no form", not failure** (finding 2).
5. **Record the system build that computed the stored forms, and recompute in the background when it changes**
   (finding 5).
6. **Ask per language at run time** what the system offers (finding 1), and never call `requestAssets` without a
   decision: it downloads from Apple, which no search may cause unasked.

## What was not checked

- How fast the tagger is per word at a million messages: part C measures it.
- Whether macOS downloads Dutch or other languages' data by itself over time, and when.
- Word forms with the system language set to something other than English (this Mac's settings were not changed).
