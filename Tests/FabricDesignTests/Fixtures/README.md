# FabricDesignTests fixtures

Data the design tests read by path, excluded from the target's sources in `Package.swift` (W14.16):

- `Theme-aubergine.json`: `FabricTheme.aubergine` as data (DESIGN.md 2.7.1). `themeRecordMatchesItsFixture` encodes the
  constant and compares it with this file, and `designTokensMatchTheSpecTables` compares this file with 2.6's [T] values.

- `Locales/de.lproj` and `Locales/ar.lproj`: German and Arabic for the base keys of `Localization/en.strings` that set G's
  states show (DESIGN.md 4.6, 5.3; W13.2). `LocaleRenders` copies one beside the child process's helper, where
  `L10nResolver.main` reads it as the app reads `Contents/Resources/<language>.lproj`. Fabric ships English only; these
  tables exist for the renders.
