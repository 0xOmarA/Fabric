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

13. **Guest accounts.** A guest (`guest_access.md`: an account with no password, made by `POST /register?kind=guest`) is
    a stored account like any other, marked as a guest in the account registry, and offered on servers that speak Matrix
    v1.2 or later. It survives quitting and relaunching, the background agent owns it so its notifications arrive while
    the app is closed, and it can be turned into a full account. Its runtime is built from a guest profile that never
    starts work the module does not allow (cross-signing, key backup, account data, read receipts, typing, presence,
    media upload, link previews, creating rooms and more). The one request coordinator sends a guest's token only with
    the operations the module lists, so a request outside the list never leaves the Mac. The list grew between Matrix
    versions, so a guest uses only what the server's advertised version includes (removing the display name, for
    example, needs v1.16). Everything the module allows is offered, including inviting, removing and banning people
    through the room-state write the module lists (an invitation to someone on another server may not arrive, because
    some servers, tuwunel among them, do not send that write to other servers, so the invite sheet gives a guest a short
    hint that a full account can invite them reliably), and verifying another person's device by comparing emoji, in a
    direct chat the guest has joined or otherwise by messages to that person's devices, never by posting in a group
    conversation; the trust stays on the Mac until the guest becomes a full account, which then signs it with its new
    cross-signing identity. The same holds for every account: a verification any device makes before it holds the
    account's signing key is signed once it does. A verification request notifies a guest exactly as it notifies a
    member. A guest has one device and no key backup, so it cannot ask for message keys it missed: such messages become
    readable only if their keys arrive later or are imported. Actions that need a full account are not offered; where a
    guest reaches for one, Fabric explains it and offers "Create Account…". When a room stops allowing guests, Fabric
    follows the server: the guest leaves the room only when its server removes it, and the room then says it no longer
    allows guests. Read positions and the direct-chat flag stay on the Mac and are published when the guest becomes a
    full account. Upgrading goes through `/register` with `guest_access_token`; a server that upgrades in place keeps
    the Matrix ID, the device, the rooms and the keys, and Fabric then runs the normal first sign-in work
    (cross-signing, the backup offer). Fabric checks what the server did instead of assuming it, and tries only where
    the server reports the account as a guest: an upgrade onto another device continues in a new store that carries over
    what the guest held (its message keys and verifications, as every new session of a user on this Mac now copies them
    from that user's old sessions) and replaces the guest in one step once the new device's sign-in is safely stored, so
    the two never run side by side, even after a crash; the next launch completes or undoes a half-created new device
    whatever became of the guest, never deletes one whose data it cannot read, and a new device whose sign-in was not
    stored is undone while the guest's own device continues as the full account; signing in as the guest's user through
    Add Account replaces the guest the same way; another user is added as a separate account; and a server that
    cannot upgrade guests (tuwunel answers `M_USER_IN_USE`) is recognised as such, with a separate new account offered
    instead. A token rejected while an upgrade is unresolved pauses the account until its result is known; it never ends
    it. Removing a guest sends no logout (the module does not list it) and, unless the user unticks "Leave
    conversations", leaves its rooms so nobody keeps sharing messages with a device that will never return. While an
    upgrade's result is unknown, removal leaves no rooms, because the token may already belong to the full account, and
    an upgrade the server had in fact finished is completed instead of removed. The design is EI 1.36, DC 9.10, PN 1.3.7 and ES 1.4.7,
    built by PLAN W12.5 and W12.4 (CR-W12-19). Settled under the same delegation once the design reviews converged:
    finishing or undoing a half-created account at the next launch, carrying an old session's message keys and
    verifications into a new one, and signing the verifications a device made before it held the account's signing
    key serve every account, not only guests, so they are their own package (W12.5), which the guest package (W12.4)
    builds on; verifications are carried over only from old sessions this Mac created (a
    session copied from another Mac gives its message keys but not its verifications, while an older copy of this
    Mac's own session gives both); and signing the same user in twice as a full account stays allowed, as it is
    today (EI 1.36, residual risks).

14. **App icon.** Lace is an ivory linen medallion with eight broad scallops and two quotation marks cut through it as transparent negative space.
    The cloth stands for Fabric and the quotation marks for messaging. It ships as the Icon Composer document `Packaging/AppIcon.icon`
    (delivered as `Fabric.icon`), whose background fill and foreground layer stay separate so macOS draws the system's rim,
    highlights and appearance variants: a periwinkle blue tile in the default (light) appearance and a graphite tile in dark, and
    the app shows whichever the system uses. `Packaging/AppIcon-1024.png` and `Packaging/AppIcon-Dark-1024.png` are its flat
    1024-pixel exports. The art is final; DESIGN.md's app-icon paragraph says how the bundle carries it.