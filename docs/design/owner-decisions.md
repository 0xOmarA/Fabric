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
15. **Features follow what the server and room support.** Fabric offers an action, control, field or option only where it can work
    for the account's server and, for a room action, for that room. The deciding facts are the spec versions the server advertises
    in `GET /versions` and its `unstable_features`; the server's capabilities in `GET /capabilities` (`m.change_password`,
    `m.room_versions`, `m.set_displayname`, `m.set_avatar_url`, `m.3pid_changes`, `m.get_login_token`, `m.profile_fields`); the
    room's own version (knocking needs room version 7 or later, restricted joins 8, `knock_restricted` 10 and additional creators
    12, and the version decides the redaction and power rules); the server's authentication API (legacy or OAuth 2.0, with
    `oauth_aware_preferred`); the account's access (guest or member, `AccountCapabilities`); and the user's power in the room.
    What the server or room does not support is not shown at all. A control is disabled only for a temporary state: offline, an
    operation in progress, nothing selected. Where hiding would leave the user unable to tell why something they expect is
    missing (creating a room of a version the server does not offer, for example), a short explanation sits where the control
    would be. Display never depends on these facts: Fabric always shows what it receives. Every surface names the fact that gates
    each of its actions, and tests check both sides: offered on a server that supports it, absent with the spec-minimum proxy
    profile and with an older advertised version. Set under the delegation of decision 16; DESIGN.md 3.0 carries it as a rule.
16. **Open questions of the spec audit.** The goal is a Fabric that is complete against Matrix v1.19, useful
    and pleasant to use. Each answer follows decision 15. Spec paths are under `.tools/matrix-spec/`; the packages that build an
    answer close it.
    1. **Sign-in provider pictures** (`sso_login_flow.yaml`, `identity_providers` `icon` and `brand`). Each provider's button
       shows the picture the server sends (`icon`, an `mxc` URI), small and leading, fetched through the server's media endpoint
       that the spec allows before sign-in; when it cannot be fetched, the button shows the name alone. Fabric ships no brand
       artwork of its own and draws no logo from `brand`. W11.4, W14.11.
    2. **Policy server** (`policy_servers.md`, Client behaviour and removing `m.room.policy`; `policy_server.yaml`). Room
       Settings > Moderation lets a room admin set the room's policy server (Set…: type a server name; Fabric looks up its key and shows it
       before saving) or remove it (Remove: cleared at once after a confirmation). Read-only without the power to change
       `m.room.policy`; hidden when the server or room does not support policy servers (the module is v1.18). W12.2, W14.10.
    3. **Co-creators at room creation** (`rooms/v12.md`, `additional_creators`; the `m.room_versions` capability). New Group or
       Room offers a per-person Co-creator option under People, shown only when the room version Fabric will create supports
       additional creators: version 12 or later, offered by the server's `m.room_versions`. W14.10, W12.2.
    4. **Screen sharing during a call** (`voip_events.md`, Streams; `sdp_stream_metadata` purpose `m.screenshare`). Sharing starts
       and stops at any time once the call is connected, through an `m.call.negotiate` that adds or removes a stream labelled
       `m.screenshare`; the call window's Share Screen button works as FaceTime's does. Sharing chosen before the call still
       works. W4.5, W8.4, W14.12.
    5. **Messages from a device its owner has not cross-signed** (`end_to_end_encryption.md` lines 68-71: such messages "cannot be
       trusted and SHOULD NOT be displayed to the user"). They are collapsed: the bubble says the message is from an unverified
       device of the sender and offers Show Message, and the authenticity shield stays. Notifications and room-list previews say
       that the sender sent a message from an unverified device, without its text. This follows the spec and EI 1.23; DESIGN.md
       3.8.3, surface map 14.1 and the notification builder follow it. W14.5, W7.2, W5.1.
    6. **Mentions of you** (`mentions.md` lines 84-88: a mention of the current user is shown differently, and can come without a
       link). A pill that names you is drawn in the accent colour (other pills keep the text colour); a message that mentions you
       only through `m.mentions` or a keyword or highlight rule gets a small "@" mark outside the bubble on the side away from the
       sender. Message items carry an own-mention flag. W14.5.
    7. **Time zone and custom profile fields** (`profile.yaml`; `m.tz` and the `m.profile_fields` capability, v1.16). Settings >
       Accounts gets a "Share my time zone" checkbox, off by default: on, Fabric sets `m.tz` from the Mac's time zone and keeps it
       current; off removes the field. A person's details show their local time when they share `m.tz`. Both appear only where
       the server supports profile fields (v1.16 and `m.profile_fields`). There is no editor for other custom fields. W5.3,
       W14.9, W14.8.
    8. **Identity server** (`identity-service-api.md`; client-server API, Notes on identity servers, `m.identity_server` account
       data). Fabric asks once per account, the first time an email or phone feature is used: it names the recommended server,
       offers Use, Choose Another… and Don't Use, and stores the answer in `m.identity_server` so the user's other clients follow
       it. Settings can change it later. Fabric accepts the identity server's terms when it requires them. W2.1, W5.3, W12.2,
       W14.9, W14.10.
    9. **Maths** (`instant_messaging.md` lines 428-432, Mathematical messages). Fabric typesets the basic LaTeX maths the spec
       describes with its own native typesetter in the text layout engine (no web view, no third-party renderer), built by its own
       package, W12.6, which runs beside wave 14. Unknown commands fall back to the sender's HTML version, and the LaTeX source is
       available on demand. The repair that shows the sender's HTML version lands first. W3.5, W12.6.
    10. **Room account data read** (`account-data.yaml`, `getAccountDataPerRoom`). Fabric reads room account data from sync only;
        ES 3.1's `account-data.yaml` row says `getAccountDataPerRoom` is implemented but not used by the app. W4.2.
    11. **Refresh tokens on password sign-in** (client-server API, Refreshing access tokens; `login.yaml`, `registration.yaml`,
        `refresh.yaml`). Password sign-in, sign-in by login token, registration and same-device re-login ask for a refresh token
        (`refresh_token: true`), renewed silently by the existing refresher; tests run against tuwunel. W4.3, W11.4.
    12. **OAuth renewal failing with an unclear 4xx** (client-server API lines 2468-2474, Refresh token grant: after a 4xx "the
        client should consider the session logged out"). Every 4xx renewal failure (an empty, HTML or non-OAuth body) goes
        through the existing check of whether the current access token still works: while it works, Fabric retries later; when
        the server refuses it, the session ends (soft logout keeps the data). Tests cover an empty 400, an HTML 404 and a
        non-OAuth JSON 400. W4.3.
    13. **Discarding old message keys** (`olm-megolm/megolm.md` lines 338-342, the option to discard historical conversations). Not
        offered: Fabric keeps message keys, key backup and key export hold copies anyway, and evicted history depends on them.
        W5.1.
    14. **Server ends a session for good** (client-server API lines 667-672, Soft logout: the state of a destroyed session "must
        not be reused and must be discarded"). Today's design stays as a deliberate, recorded exception to the discard rule: the
        old store stays untouched until the user agrees to delete it, the next sign-in copies only its message keys and the
        user's own verifications, and the old device identity is never reused. Rules C30 (DC) and C59 (ES). W5.3, W12.5.
    15. **Who receives message keys by default** (`end_to_end_encryption.md` lines 54-60: no room keys to non-cross-signed devices
        by default). By default only devices their owner cross-signed receive keys; a user without cross-signing gets withheld
        notices with the reason unverified. Settings and a per-conversation override can choose a looser policy. Tests with nio
        set the policy explicitly or cross-sign nio. W6.2, W14.9, W14.8.
    16. **Search order** (`search.md`, `order_by`). Newest first everywhere, as DC D23 and DC 14.9 explain. W6.3.
    17. **Notification summary list** (`push.md`, Listing Notifications). A Mentions list built from Fabric's own notification
        records: every account, encrypted rooms included, newest first, and each row opens its message. It holds highlight
        records only: messages that mention the user (a pill or `m.mentions`), `@room`, and those matching a keyword or a
        highlight rule. Records that only notify are left out, even in a conversation set to alert for every message; those
        messages are already in the transcript and under Unread, and in a busy room they would bury what a list named Mentions
        promises. It is reached from a Mentions entry in the sidebar's Filter menu and from the Dock menu's Mentions header, and
        needs a stored, bounded history of highlight and notify decisions in W7.2. W7.2, W14.4, W14.14.
    18. **Conversations the user no longer belongs to** (client-server API, Room membership; `leave.yaml`, `forget`). A
        conversation the user was removed or banned from stays in the conversation list as a held conversation: its row and its
        transcript carry a line saying the user was removed or banned (with the reason when one was given), and it offers Forget
        Conversation… under the forget facts of DESIGN.md [S4]. Losing a conversation to someone else's action should not look
        like it vanished. A conversation the user left on another device leaves the list, since the user chose that. W14.4,
        W14.7, W14.13.
    19. **Maths source** (`instant_messaging.md` lines 428-432, Mathematical messages). The source view of answer 9 stands: a
        formula's tooltip on hover and its VoiceOver reading give its LaTeX source (DESIGN.md [C6], tested by
        `mathsFormulaShowsItsLaTeXSourceOnHover`). Until W12.6 lands, formulas show the sender's HTML version. W14.5, W12.6.
