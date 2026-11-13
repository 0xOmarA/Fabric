# Dependencies

Fabric uses third-party code where a trusted project already does the job. It does not rebuild what a sound dependency provides, and it does not take a dependency it cannot trust. This file says how to tell the two apart, and lists every dependency in use.

The risks this guards against: a package that is malicious or becomes so; one from an author nobody knows; one that stops being maintained and holds us back; one that is painful to work with; one that does not give the function or the guarantees Fabric needs; one that is buggy.

## Order of preference

1. An Apple system framework that ships with macOS. It adds no supply chain at all. Always look here first.
2. A package published by Apple or the Swift project.
3. A package from an established organisation or a long-standing project with several maintainers.

Nothing made by Element goes into the app's code, whatever its standing (no matrix-rust-sdk, no vodozemac). Element servers may be used in tests.

## The gates

A dependency that ships in the app must pass every gate. Each answer is written down with a link to the evidence, checked on the day, never from memory. A gate that cannot be verified is a gate that failed.

**Who is behind it**
- A named organisation or named maintainers with a public record of other work. No anonymous or newly created accounts.
- At least two people can release it, or an organisation owns it.

**Established**
- Its first stable release (1.0 or later) is at least two years old.
- It is widely used: named, well-known projects depend on it, and the public counts agree (dependents on the Swift Package Index and GitHub, not stars alone, which can be bought).

**Maintained**
- A release in the last twelve months, and recent issues and pull requests get answers.
- It builds on the current toolchain in the Swift 6 language mode without patches from us.

**Safe to bring in**
- No open security advisory against the version we would use (check the GitHub advisory database and OSV).
- A permissive licence (MIT, BSD, Apache 2.0). No copyleft licence that would bind the app.
- No code that runs at build time: no build plugins, no command plugins, no macros, no build scripts, unless the package is Apple's or the Swift project's. Read its `Package.swift` and the manifest of everything it pulls in before the first build.
- No prebuilt binaries, unless published by the organisation itself with a checksum (WebRTC is the one case today).
- Every package it depends on passes these same gates. Fewer is better; a package with a deep tree fails on that alone.
- No telemetry and no network use beyond what its job is.

**Gives what Fabric needs**
- It does everything the part it replaces does, including what the Matrix spec requires of that part.
- It keeps Fabric's guarantees: a Swift interface with real types, correct under strict concurrency, no unsafe code needed in our code to use it, nothing that logs user content, nothing that waits on real time where our tests need a clock.
- It is no slower on the work Fabric does with it. Measure it; do not assume.
- The existing tests of the part it replaces pass against it unchanged. Those tests are the contract. Where a test had to change, the reason is written down.

**Cheap to leave**
- One Fabric module wraps it and is the only place that imports it. The rest of the code sees Fabric's own interface, so the dependency can be replaced without touching its users.
- Its types do not appear in Fabric's other modules.

Tools used only by tests and scripts (the Python peers, test servers) never ship. They must still be established, maintained and pinned, and pass the "who is behind it" and "safe to bring in" gates.

## When a swap is worth doing

Working in-house code is not replaced for its own sake. Replace it when a dependency that passes every gate does at least one of these:

- removes a kind of defect or a security risk the in-house part carries;
- provides something required that is not built yet;
- deletes more code and tests than the swap costs, where the in-house part is still costing work.

A swap is done on its own branch, behind the wrapping module, and merges only when the contract tests pass and the measurements are in.

## Keeping them

- Every dependency is pinned to an exact version, and `Package.resolved` is committed.
- An update is its own commit: read the changes, check advisories, run the full test suite.
- A lint rule allows a third-party import only in its wrapping module.
- A dependency that stops passing a gate is replaced or brought in-house, and this file says which.

## In use

| Dependency | Version | From | Licence | Replaces or provides | Wrapped by | Added |
|---|---|---|---|---|---|---|
| WebRTC (binary framework) | M154 | Google | BSD 3-clause | Voice and video calls | `FabricCallMedia` | 2026-10 |

## Used only by tests and scripts

Nothing here ships or is linked into the app; `scripts/acceptance` row K1 reads only the table of "In use" as what the bundle must ship and link.

Tools: tuwunel (homeserver), matrix-nio, vodozemac bindings, aiortc and the MCP Python SDK, all under `.tools/` and never shipped.

Test data, checked in and never shipped, read only by `ParserConformanceTests` (FabricRichTextTests):

| Corpus | Pinned at | From | Licence | Evidence, checked 2026-11-13 | Where |
|---|---|---|---|---|---|
| html5lib-tests, tokenizer tests | commit `c5495c539ca8a79c3c5107f5f14010bcff9a35d5` | [html5lib organisation](https://github.com/html5lib/html5lib-tests) | MIT | Organisation-owned; maintained by people from browser and standards work (top contributors hsivonen, annevk, jgraham, gsnedders, zcorpan); in use since 2013; last commit 2026-11-05. JSON data only: nothing runs, no build step, no dependencies. | `Tests/FabricRichTextTests/Fixtures/html5lib-tokenizer` |
| web-platform-tests, HTML tree construction (`.dat`) | commit `4aa56d3beafc5655fa55491169eb14845b44eab3` | [web-platform-tests organisation](https://github.com/web-platform-tests/wpt/tree/master/html/syntax/parsing/resources) | 3-clause BSD | Organisation-owned cross-browser test suite; html5lib-tests moved its tree construction tests here in June 2026 (its README says so); last change to these files 2026-10-16. Text data only. | `Tests/FabricRichTextTests/Fixtures/wpt-tree-construction` |

Each file's git blob hash was checked against the repository's listing when it was fetched, its SHA-256 is in the folder's `SOURCE.md`, and the test checks it, so the corpus cannot change unnoticed. No advisory database covers test data; neither corpus is code.

## Considered and refused

Every candidate that fails a gate is recorded here with the gate it failed, so nobody evaluates it twice. Evidence is from the primary sources named, checked on the date given; advisories from [OSV](https://osv.dev) (ecosystem SwiftURL) and [GitHub's advisory database](https://github.com/advisories) (ecosystem swift).

| Candidate | Version checked | For | Refused on | Evidence (2026-11-13) |
|---|---|---|---|---|
| [SwiftSoup](https://github.com/scinfu/SwiftSoup) | 2.14.4 | FabricRichText's HTML tokenizer and tree builder | **Established**: "widely used" cannot be verified. Also the swap no longer pays (below). | GitHub's dependents page lists 0 repositories and 0 packages; the Swift Package Index shows no dependents; 5,141 stars prove nothing alone. Passed: owner a personal account (scinfu), every GitHub release published by a second person (aehlke); MIT; no plugins, macros or package dependencies; Swift Package Index reports no data-race errors; 0 advisories; release 2026-11-12. Does not pay: Fabric's parser now matches all 6,699 applicable html5lib-tests tokenizer cases and every applicable web-platform-tests tree case except 10 where a link covers different text and 4 `selectedcontent` copies; the sanitiser stays either way, and SwiftSoup's DOM is reference types where Fabric's tree is a value. |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | v7.12.0 | FabricSQLite's connection and statement layer | **Who is behind it**: one person can release. | Personal account (groue); all 40 GitHub releases published by groue; 10,998 commits by groue, 55 by the next contributor. Its manifest also pulls SQLCipher.swift and swift-docc-plugin. Would replace about 800 lines that count every statement and page for the counted tests; the test VFS and power-loss model have no GRDB counterpart. 0 advisories. |
| [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) | 0.12.1 | FabricMCP's Model Context Protocol layer | **Established**: no 1.0 release. **Safe to bring in**: a dependency it cannot be pinned with. | Organisation-owned, releases by two people (mattt, movetz), latest 2026-05-07, but still 0.x. Its manifest declares swift-docc-plugin on `branch: "main"` and depends on a personal account's package (mattt/eventsource); GitHub reports its licence as NOASSERTION. Fabric serves three protocol revisions, including 2026-07-28. 0 advisories. |
| [SwiftMath](https://github.com/mgriebling/SwiftMath) | 1.7.3 | FabricTextLayout's maths typesetter | **Maintained**: no release in twelve months. **Who is behind it**: one person releases. | Last release 2025-08-03; personal account, every release by mgriebling; 410 stars. It also draws into its own views, not into the `PreparedText` boxes the timeline caches and clips. 0 advisories. |
| [libolm](https://gitlab.matrix.org/matrix-org/olm) | 3.2.16 | Olm and Megolm (FabricCrypto) | **Maintained** and **safe to bring in**: deprecated, open advisories. | Its README says "libolm is now deprecated"; last activity 2024-08-20; CVE-2024-45191 (AES cache timing), CVE-2024-45192 (base64 timing on group session keys) and CVE-2024-45193 (Ed25519 malleability) affect every version through 3.2.16. Its successor, vodozemac, is Element-made and excluded. No other Olm implementation exists to consider, so the encryption core stays in-house. |

Apple facilities considered and not adopted (no gates apply; recorded so the question is not reopened without new facts):

| Facility | For | Why not | Evidence (2026-11-13) |
|---|---|---|---|
| String catalogs (`.xcstrings`, `xcstringstool`, `String(localized:)`, generated string symbols) | FabricStrings, as the whole strings runtime | It does not keep Fabric's guarantees. It formats integers with the locale's digits and separators, never re-checks a translation's placeholders with a fallback to the base, and does not isolate inserted text for bidirectional rendering. Its generated symbols are `internal`, take `String` and `Int` labelled `arg1`, and read `Bundle.module`, which the assembled app does not have (no SwiftPM resources, backbone G7). | SwiftPM 6.4 does compile a catalog in a package target (checked in a scratch package). Measured: `ar-EG` writes 1000 as "١٬٠٠٠", `de` as "1.000". What was adopted instead is Apple's `.stringsdict` plural format for the base strings' plural forms (`Localization/en.stringsdict`). Foundation's CLDR plural rules are reachable only through a table file in a bundle; they chose the right category for ru, ar, pl, lv, cy and fr in the check, so they are the way to go when a second language ships. |
| NaturalLanguage `NLTokenizer` | FabricSearch's word, trigram and CJK tokens | Its segmentation can change between macOS versions, which would orphan the keyed hashes already stored in the blind index. | Not re-measured; the reason is structural. |
| Foundation `JSONDecoder` and `JSONSerialization` | FabricJSON | They accept duplicate keys without an error, merge keys that are canonically equivalent but differ in bytes, do not keep a number's spelling, and hold a whole body in memory. Matrix canonical JSON and signatures over the original bytes need exact keys and numbers, and the stream reader exists for a measured 40,000-member state array. | Measured with `JSONSerialization`: `{"a": 1, "a": 2}` reads as one key; `"é"` (U+00E9) and `"e"` + U+0301 become one key; `1.0` writes back as `1`. A 2^53 + 1 integer did survive. |
