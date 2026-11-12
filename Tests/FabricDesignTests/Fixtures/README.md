# FabricDesignTests fixtures

Data the design tests read by path, excluded from the target's sources in `Package.swift` (W14.16):

- `ReferenceMeasurements.json`: DESIGN.md 2.12's SM and CR rows as numbers and identifiers (row, token, Fabric value,
  Slack value, relation, tolerance; `area/NNN` and the pixel region for measured rows). `tokensMatchReferenceMeasurements`
  (FabricUITests) checks every token against its row.
- `Theme-aubergine.json`: `FabricTheme.aubergine` as data (DESIGN.md 2.7.1). `themeRecordMatchesItsFixture` encodes the
  constant and compares it with this file, and `designTokensMatchTheSpecTables` compares this file with 2.6's [T] values.

- `Locales/de.lproj` and `Locales/ar.lproj`: German and Arabic for the base keys of `Localization/en.strings` that set G's
  states show (DESIGN.md 4.6, 5.3; W13.2). `LocaleRenders` copies one beside the child process's helper, where
  `L10nResolver.main` reads it as the app reads `Contents/Resources/<language>.lproj`. Fabric ships English only; these
  tables exist for the renders.

Nothing in this folder is a reference image or comes from one: Slack's images stay in `.build/design-refs/slack/` of the
main checkout and are never copied into the repository, and no text here describes the people in them (DESIGN.md 2.12,
5.6).
