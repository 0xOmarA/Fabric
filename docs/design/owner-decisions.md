# Owner decisions on the design direction

These decisions are binding. Where DESIGN.md or the research notes say otherwise, these win, and DESIGN.md is updated to match.

1. **Basis.** Fabric's look and feel follows Messages as it ships with macOS 27, Liquid Glass included, tuned only where Matrix needs it.
   Surfaces Messages lacks follow the matching Apple app.
2. **References are not features.** Messages screenshots guide the look, feel, interactions and placement only. Features come only from
   the Matrix specification and Fabric's design documents (REQUIREMENTS, PLAN section 2, the architecture documents). Anything Messages
   shows that those do not cover is not added and never hacked in (DESIGN.md 1.4 lists them).
3. **Light mode.** No light-mode captures will come. Light mode uses Apple's standard light palette: system semantic colours, materials and
   glass. Light values are never invented.
4. **Settings (D13).** Fabric's Settings follows Messages' own classic form (capture 45a): tabbed toolbar, right-aligned labels,
   checkboxes, pop-ups and sliders. It does not use System Settings' grouped sidebar style.
5. **Sent bubbles.** Use Messages' position-dependent gradient (light cyan near the top of the transcript to system blue near the
   composer), as measured in DESIGN.md. The flat system blue is only the Reduce Transparency / Increase Contrast fallback where the spec
   already calls for one.
6. **Monograms (D35).** Dark mode uses the measured violet-grey gradient. Light mode uses the system's standard grey monogram treatment.
   The dark gradient is never reused in light mode.
7. **Schedule.** The redesign is its own phase, W14. It runs after W13.1 (engine and agent hardening). The UI-dependent final gates move to
   W13.2 after W14. The owner delegated the scheduling, so this split stands as planned.

8. **Checkpoint 1.** The direction shown in the prototype renders (main window dark and light, a group conversation, Details,
   Settings, sign-in) is approved. The [CP1] defaults of DESIGN.md 1.7 that the owner did not change stand.
9. **Green bubbles (D3).** Own messages in a conversation without end-to-end encryption use the green bubble pair.
10. **Spaces (D8).** Spaces are scopes in the sidebar's Filter menu. There is no spaces rail.

11. **Tests catch gaps.** Every behaviour and edge case is covered by tests that fail when the code is wrong; gaps must surface as
    failing tests, not in audits. Line coverage is not a measure of test strength (it shows only code that no test runs). Wiring is
    tested through the production composition (capability tests), never by tests that assemble the component themselves.
12. **Wave 15.** The test-strength round is its own wave after wave 14 (PLAN wave 15). Wave 14's packages already follow the test
    rules of PLAN section 0. W13.2's final measurements run after wave 15 so they see the final code.
