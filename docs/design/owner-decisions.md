# Owner decisions on the design direction

These decisions are binding. Where DESIGN.md or the research notes say otherwise, these win, and DESIGN.md is updated to match.

1. **Basis.** Fabric's look and feel follows Messages as it ships with macOS 27, Liquid Glass included, tuned only where Matrix needs it.
   Surfaces Messages lacks follow the matching Apple app.
   Superseded on 2026-10-28 by decision 19.
2. **References are not features.** Messages screenshots guide the look, feel, interactions and placement only. Features come only from
   the Matrix specification and Fabric's design documents (REQUIREMENTS, PLAN section 2, the architecture documents). Anything Messages
   shows that those do not cover is not added and never hacked in (DESIGN.md 1.4 lists them).
   Stands. Since 2026-10-28 it applies to the Slack references in the same way (decision 19).
3. **Light mode.** No light-mode captures will come. Light mode uses Apple's standard light palette: system semantic colours, materials and
   glass. Light values are never invented.
   Superseded on 2026-10-28 by decision 19: light is designed from Slack's light captures (DESIGN.md D34).
4. **Settings (D13).** Fabric's Settings follows Messages' own classic form (capture 45a): tabbed toolbar, right-aligned labels,
   checkboxes, pop-ups and sliders. It does not use System Settings' grouped sidebar style.
   Superseded on 2026-10-28 by decision 19 and retired with the Messages look. Settings uses Slack's Preferences layout (DESIGN.md D13, 3.24).
5. **Sent bubbles.** Use Messages' position-dependent gradient (light cyan near the top of the transcript to system blue near the
   composer), as measured in DESIGN.md. The flat system blue is only the Reduce Transparency / Increase Contrast fallback where the spec
   already calls for one.
   Retired on 2026-10-28 with the bubbles (decision 19; DESIGN.md D2).
6. **Monograms (D35).** Dark mode uses the measured violet-grey gradient. Light mode uses the system's standard grey monogram treatment.
   The dark gradient is never reused in light mode.
   Replaced on 2026-10-28 by decision 21.
7. **Schedule.** The redesign is its own phase, W14. It runs after W13.1 (engine and agent hardening). The UI-dependent final gates move to
   W13.2 after W14. The owner delegated the scheduling, so this split stands as planned. On 2026-10-27 decision 18 lifted the
   W13.1 gate: wave 14 no longer waits for W13.1, whose checks move into the test overhaul in deterministic form.

8. **Checkpoint 1.** The direction shown in the prototype renders (main window dark and light, a group conversation, Details,
   Settings, sign-in) is approved. The [CP1] defaults of DESIGN.md 1.7 that the owner did not change stand.
   Superseded on 2026-10-28 by decision 19. The defaults it approved that survive are the decisions DESIGN.md 1.7 marks as standing.
9. **Green bubbles (D3).** Own messages in a conversation without end-to-end encryption use the green bubble pair.
   Replaced on 2026-10-28 by decision 24.
10. **Spaces (D8).** Spaces are scopes in the sidebar's Filter menu. There is no spaces rail.
    Replaced on 2026-10-28 by decision 20.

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
        Replaced on 2026-11-16 by decision 26: "Most Relevant" by default, with "Newest" and "Oldest".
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
17. **Agent access: an MCP server that is always running.** The MCP interface runs independently of the GUI. Its initial tools and extension rules follow.
    1. **Always on, in the agent.** The server runs in the headless agent role, which launchd starts at login and keeps
       alive, so quitting the app never stops it. It works whichever process owns an account: reads come from the
       account store, writes go in as the durable commands the interface already uses, and the owner carries them out.
    2. **Only the initial tools are built.** Later operations are not implemented and switched off. The architecture
       makes each one trivial to add. The extension contract, settled by the product owner on 2026-10-22: one
       definition and one scenario test per tool, and the first tool over a new command kind or read model also adds
       that kind's or model's one registration (its class, status and preview, or its read model's registration); that
       registration is part of the contract, not framework work. The definition is one Swift file (name, description,
       typed input and output whose JSON Schemas come from the Swift types, scope, the effect from which the MCP
       annotations follow, the server or room fact that gates it under decision 15, and a body that calls an existing
       engine API); the production catalog is generated from those files, so there is no catalog line to add. The
       scenario test is one file written with the shared test kit, holding any setup the kit's world roles do not give
       and, for a read model the tool is the first to read, that model's leak probe, so no tool edits the kit. A
       kind's registration sits beside its engine code (the class of each of its values, its status, success and
       preview); a read model's is its `AgentReadable` conformance beside the model plus its leak probe in that
       scenario file (AA 19.1). Kinds and models are registered when first used, never ahead of use, because the
       owner's correction rules out building later abilities in advance, and a registration nobody drives would be
       behaviour without a test. Transport, client approval, schema generation, paging,
       errors, audit, gating, rate limits and logging are the framework's, and twenty-three generic tests run for every tool
       with no test edit. Every mechanism a later tool needs (paged queries, durable commands with an operation handle
       and status, progress and cancellation, interactive steps, live updates, media, several accounts) is built now
       and proven by a test-only fixture tool.
    3. **The initial tools.** `list_accounts`, `list_conversations` (joined and invited, with filters),
       `get_conversation`, `read_messages` (paged both ways, around a message, optional `mark_as_read` defaulting to
       false), `wait_for_events`, `send_message` (Markdown, optional reply and thread), `search_people`,
       `message_person` (reuse a direct chat or start one, with an optional first message), `search_public_rooms`,
       `join_conversation`, `respond_to_invite`, `get_my_profile`, `set_display_name` and `rename_conversation`, plus
       `get_operation` and `cancel_operation`, which every command tool needs.
    4. **Events in the first version.** New messages, mentions of the user, invitations, direct chats from someone new,
       conversation renames, display name changes and membership changes reach connected clients through resource
       updates, list-change notifications and, for Claude Code users who opt in, Claude Code channels. Because today
       only a tool result reaches the model in every client (AA 0.2), `wait_for_events` is the primary route: it blocks
       until events match the caller's filter or a bounded timeout passes, and returns a cursor so nothing is missed
       between calls. Back-filled history never counts as a new event.
    5. **Safety.** Local only: clients start the bundled `fabric-mcp` helper, which reaches the agent over an XPC
       service; no network listener exists. The agent identifies the client app from the kernel's record of which
       program started the helper, and reads that program's code signature (never the name it claims). Because
       Fabric's signing key is in the login Keychain, any program of the same user could sign itself as Fabric, so no
       protection rests on Fabric's own signatures (AA 0.5). The user approves each client app once, in Fabric's own
       sheet, with a
       scope (Read Only, the default, or Read and Send) and a choice of accounts; notifications only point to the
       sheet, and Return never grants. Approving a terminal, an editor that hosts extensions, a script interpreter,
       a command-line agent such as Claude Code, a remote session or any other program that is not an application
       macOS started needs an explicit acknowledgement, because any program that can run that host gets the access.
       Grants are sealed under the account's key and written only by the app. Every write, refusal and approval is recorded in an activity log
       the user sees in Settings > Agents, holding references, never text. Text written by other people is marked as
       data in every result and never appears in tool descriptions, errors or pushes. Rate limits and daily quotas
       apply per client. Encrypted conversations are read decrypted from the store and sent through the owner's
       encryption, and the approval sheet says that what an app reads goes to its AI service.
    6. **Same rules as all of Fabric.** Swift with structured concurrency, the performance budgets, verified as decision
       18 states (deterministic work-count tests gate; wall-clock figures are reports; this replaces the original "with
       Budget tests", 2026-10-27) (no cost while no client is connected beyond the measured costs accepted below: one journal row per event for
       an account with an approved app, and a resident agent for a user with background delivery off), typed inputs, outputs and errors, `os.Logger` with Fabric's privacy
       rules, the MCP protocol implemented in house with no Swift package added, and tests that drive the server with
       the official MCP Python SDK against tuwunel and nio through the production composition. The client measurement
       adds one unsafe island file (`ProcessCodeCalls.swift`, BB 1.6), recorded as a change record.

    Settled by the product owner on 2026-10-22 (under the owner's delegation; AA builds each as written here):

    - **On by default, with on-demand syncing: accepted as designed.** Agent access is on by default. With background
      delivery off and the app closed, the agent owns an account only while agent work needs it, and then syncs and
      executes without posting any notification. Its cost is honest: for a user with background delivery off, it
      keeps an agent process resident where there was none (AA-B13), within the agent's BB 9.1 census and wakeup counts (decision 18). Reason: the owner
      requires the server to be always running, and quitting the app must never stop it. Design note, not part of the
      answer: the same resident agent also exists before the first sign-in and after the last logout
      (`serving(.noAccounts)`), with less to do; AA-B13 measures it beside the delivery-off case.
    - **Grant defaults: accepted as designed, the asks superseded on 2026-11-15.** Since 2026-11-15 (the lead's
      decision on the audit of what reaches other people, rows 5 and 17) asking first is the default: a program asks
      before messaging someone new, creating a room or chat, joining, answering an invitation, renaming a conversation or
      changing the display name, each turned off per program in Settings, and an upgrade turns none off (AA 4.2). The
      text below is the 2026 decision as first taken. Encrypted conversations are included in a grant; "Ask before messaging
      someone new" is off; "Ask before joining conversations" is off, so joining a conversation the user has not
      joined needs no confirmation; "Notify me when it sends" is on; pushes into Claude Code sessions are off and carry
      identifiers only unless the user opts in. Reason: the owner named messaging new people a basic operation. The
      approval sheet shows both confirmations as visible options under Read and Send, so a user who wants them can
      turn them on when approving an app (AA 4.2, 4.5; DESIGN.md
      3.24). The design's security proposal had recommended both on (its D5: first contact is the main way a steered
      model exfiltrates or spams; its threat T7, mitigation 5: a confirmation before joining a room the user has not
      joined). That trade-off stays stated in AA's threat model (4.1, R7): with both off, a model steered by
      someone's message can send what it read to a stranger, or join an attacker's room, with no click from the user,
      and the user learns of it from the send notice and the activity log afterwards.
    - **Files from this Mac ask first: accepted.** No initial tool takes files, but the mechanism is built now: before
      any file is read from a path, Fabric shows the file, its size and where it goes, and waits for Allow ("Ask
      before sending files from this Mac", on); hidden folders, `~/Library`, Fabric's own data and anything outside
      the home folder and external volumes are refused outright. Reason: the client's own file permissions do not
      apply to a path an MCP tool receives, so without this a steered model could send `~/.ssh` or the Messages
      database (AA 7.7).
    - **Agent notices follow the agent access setting, not background delivery: accepted.** The approval request,
      step, "needs you" and "sent" notices are posted while agent access is on even when background delivery or
      "Notifications on this Mac" is off. Reason: they are about what an approved app is doing, not about messages;
      otherwise approval and steps would depend on the user opening Settings by chance, and "Notify me when it sends"
      would silently do nothing (AA 2.7).
    - **Unapproved apps see every tool: accepted, as a recorded exception to decision 15 for the pre-approval list
      only.** Before approval an app is listed every Read and Send tool, whatever the grant or server allows. Reason:
      Claude Desktop keeps the first list it sees, and an empty list before approval would make its users start a new
      conversation after every approval. The exception ends at approval: the server then sends
      `notifications/tools/list_changed`, so a client that refreshes gets the list gated by the grant and the server's
      facts, and Fabric's check at call time always refuses what is not allowed, for a client that keeps its first
      list too (AA 4.4, 5.6).
    - **The event journal's small cost once an app is approved: accepted.** Once any app is approved for an account,
      the account's sync writes one small row per new event (at most 2% of a sync's commit time, AA-B10), also while
      no app is connected. With no app approved it costs nothing. Reason: an app that reconnects must miss nothing,
      and writing the journal only while an app is connected would lose events between sessions (AA 8.2, 14).
    - **The XPC exception to PN 1.5: accepted.** PN 1.5's "No XPC service is used" gains one scoped exception for the
      client transport. Reason: the transport carries no decision that is not already a store row (AA 3.1).
    - **Action classes: accepted.** Read and Send admits sending, membership, own profile and room settings; security
      and account operations only with a Fabric-side step the user answers in Fabric for each one. Files may be taken
      by tools that send, change the user's picture or change a room's picture. One data table holds these rules
      (AA 4.2). Reason: what a scope allows is decided once, so a later tool never has to ask.
    - **The hardened main executable as its own package, W12.9: accepted.** It is no longer part of agent access
      (CR-W12-58). Reason: agent access does not depend on it, and it changes how the whole app is
      signed, so it is built on its own after probe AA-P5.
    - **A. Moderation by agents: under Read and Send, each operation behind the user's Allow in Fabric.** Inviting and
      removing people, changing power levels and deleting other people's messages change what others can do
      (inviting someone lets them read the room from then on). Moderation tools are admitted under Read and Send, and
      each moderation operation waits for the user's Allow in Fabric's step sheet, as security operations do. Reason: it
      keeps the two scopes the owner settled, and every operation that changes what other people can do is decided
      by the user in Fabric, never by a grant alone. It is the one-row change in AA 4.2's `ScopeAdmission` table
      (`moderation`: Read and Send `admittedWithFabricStep`), and the class is read from the command itself, not
      from the tool, so no tool can prepare a kick or a power-levels change without the step (AA 4.2). Adding a
      moderation tool later needs no framework or app change: it is one definition plus one scenario test, plus the
      registration of its command kind when no tool has used that kind (invite, kick and ban need none, since
      `sync.membership` is registered; a power-levels tool registers `sync.editSharedDocument`) (AA 4.2, 19.1, 19.3,
      R17).

18. **Tests are deterministic and fast.** `docs/TESTING.md` holds them in full with the mechanisms and lint rules (L17 to L28) that
    enforce them; REQUIREMENTS carries them under "Test rules".
    1. **No flaky test exists.** A test that passed and failed on the same tree of develop is deleted the same day and its
       ID recorded in `scripts/test-verdicts.txt`, so a run that still discovers it fails. Where its behaviour matters, a
       deterministic replacement is written under a new name. Retries, reruns alone, longer timeouts and load exemptions are
       not allowed. A flip seen only on a branch blocks that branch until it fixes the cause.
    2. **No test waits on real time.** Timeouts, intervals, expiries, backoff, debounce and scheduling run on an injected
       clock the test advances, in the Swift tests and in the Python peers and proxy.
    3. **Leaks and growth are checked by exact counts** after N operations or N simulated hours. Footprint, heap and slope
       readings never gate.
    4. **Performance is checked by deterministic work counts** (statement steps, rows read, requests, decryptions, layout
       passes, bytes held). Wall-clock figures go only into reports that never fail on a number.
    5. **Crash safety is checked by in-process fault injection at every write point.** Each store kind (account store,
       inbox, registry, `agent.sqlite`, `ui.sqlite`) has at most one real-kill test.
    6. **Time targets.** Each unit test runs well under 1 s (ceiling 10 s); each integration, interop, system, ui, calls or
       process test under 10 s (ceiling 60 s); the whole `all` run under 10 minutes; lint under 30 s. Per-test times are
       judged only by the serial `cost` run. A slow test is a work item; it is never marked flaky or deleted for time.
    7. **Server quirks are test cases.** A test whose behaviour depends on the server is parameterised over the server
       faces (`asIs`, `specMinimum`, `lazyEverywhere`, `hostile`, `skewedAge`). Whole-suite proxy sweeps
       (`FABRIC_PROXY_PROFILE`) and the `long` suite do not exist.
    8. **A rewrite never weakens what a test proves.** A slow test that proves nothing a fast test does not already prove
       may be deleted, but only after a mutation check shows the fast test catches the same defect.

    Settled by the product owner on 2026-10-27 under the owner's delegation (decision 7 and the product ownership of
    2026-10-22), to apply decision 18:

    - **W13.1's gate is lifted.** W13.1's engine fixes are on develop (fix rounds 7.3 and 7.4 have nothing left to land).
      Its soak, budget and sweep checks move into the test overhaul (run 17) in deterministic form, owned by the overhaul's
      packages; nothing waits for W13.1 any more, so W12.9, W12.10, W12.11, W14.0 and W14.2 no longer depend on it (PLAN W13.1, BB CR-W13-15).
      Reason: those checks are exactly what decision 18 forbids, and their engine findings are already fixed.
    - **The machine queue was retuned for gating work** (`.tools/testq/config.json`; the earlier file is kept as
      `.tools/testq/state/config.before-p0stop.json`). Every queued W13.1 cell and triage job was cancelled. Builds run at
      most 3 at once (start spacing kept); the W13.1 priority floors are gone; filtered test runs are admitted up to load 28
      and unit runs up to 24; full integration, interop and ui runs (class `suite`) and system runs (class `system`) up to
      load 20, at most 2 of each class at once. No gating work uses the quiet class. Reason: the overhaul's many builders need short filtered runs to start
      at once, and full legacy suites must not crowd them out. On 2026-11-07 E-QUEUE (BB CR-W13-160) reduced the queue to a
      throughput limit: the load limits, the quiet class and the `suite` and `system` classes are gone (docs/TESTING.md section 6).
    - **Every change is checked by tier** (`docs/TESTING.md` section 6 and PLAN section 0, "Checks and merging"): T0 for
      docs, T1 while building, T2 once per round by the verifier, T3 at landing, with the overhaul's transition rule until
      it exits. The overhaul exits after 10 green `all` runs on one tree (PLAN section 0, "Overhaul exit").

19. **Direction: a modern Slack.** Use an aubergine field holding the rail, the
    list pane and opaque cards that float on 8 pt of it, with glass only on the controls; on narrow windows, or if the
    on-screen check fails, the cards go edge to edge with the same colours. Slack guides the look, feel, layout and
    interaction only. Features still come only from the Matrix specification and Fabric's documents, so nothing
    Slack-only is added (workflows, apps, canvases, lists, Clips, reminders, scheduled send, Slack AI, huddle notes),
    and nothing of Slack's ships (logo, icons, illustrations, sounds, fonts); symbols are SF Symbols. Supersedes
    decisions 1, 3, 4, 5 and 8. DESIGN.md revision 3, D37 and D38.
20. **Spaces.** Spaces are tiles in the left strip, like Slack's workspaces. Replaces decision 10. DESIGN.md D8.
21. **Monograms.** People without a photo get coloured rounded-square monograms, the colour taken from the Matrix ID,
    so a person has the same colour everywhere. Replaces decision 6. DESIGN.md D23 and D35.
22. **One theme.** Aubergine only, in light and dark, with no theme picker. Themes are stored as data, so another can
    be added later without layout work. DESIGN.md D41.
23. **Dark mode, after the first renders.** Dark follows Slack's dark Aubergine theme as its captures measure it:
    neutral graphite content (about #1A1D21, hover #222529), a near-black plum list pane, a deep dark aubergine band
    and rail, and a muted selection no lighter and no more saturated than Slack's. Colours are matched to measured
    captures of the real product, one appearance at a time. DESIGN.md D42 and principle 14. Use dark aubergine for the light appearance sidebar with white text and a white selection pill (D43).

24. **Unencrypted rooms.** A room without end-to-end encryption shows a "Not encrypted" badge after its name, the line
    "Messages here are not encrypted." at the top of its history, and "(not encrypted)" at the end of the composer
    placeholder. Own messages look like any other row. Replaces decision 9. DESIGN.md D3 and D4.
25. **Padlocks and shields.** A padlock marks a room people must be invited to or ask to join (invite, knock,
    knock_restricted). Encryption never uses a padlock; it uses shields. DESIGN.md D40.

The product owner's other calls of 2026-10-28 (D39 and D44 to D54) and the rulings that settled the drafts of
revision 3 are in DESIGN.md 1.7 and Appendix C. The owner questions still open are DESIGN.md Appendix B.

26. **Search as good as Slack's.** Use whole-word matching, relevance ranking, filters and keyboard navigation across the UI and MCP. See the search spec (`docs/research/search-spec-proposal.md`,
    the lead's decisions on its open choices of the same day). This replaces decision 16 above ("newest first
    everywhere": search now orders by relevance by default, with Newest and Oldest) and DESIGN.md 1.4's row that
    excluded Slack's search modifiers, filter chips, sort menu, recent searches and People tab. DESIGN.md 3.6.8 (the window being built, its C63 and
    C64 in 3.6.8.9), C.3 item 7.

## Approved real devices in tests

Tests never make a sound, read a microphone or camera, capture a screen or raise a permission prompt (requirements,
"Test rules"). The product owner approved one exception on 2026-11-09, on DESIGN.md 4.4's grants of 2026-10-28:
`GlassScreenCheck` (`Tests/Platform/Glass/`, DESIGN.md 2.9.11) captures the glass probe shell's window with
ScreenCaptureKit through `FabricTestDriver` (`WindowCapture`), because translucency, seams, real tints and the
system's glass forms exist only on screen. It runs only in `scripts/test.sh platform --opt-in`. The driver captures
only a window of the scratch bundle `app.fabric.mac.platformtest`, never the screen or another application, and
refuses before it lists anything without the Screen Recording grant. The driver's two one-time requests start only
from the owner's setup commands (`open "build/Fabric Test Driver.app" --args --request-accessibility` and
`--request-screen-recording`), which no script or test passes (`PermissionRequestOptionTests`).

Each exception is an allowlist entry of lint L41 (`scripts/allow/L41.txt`) tagged `approved:` that names the decision
(`product owner YYYY-MM-DD`), lies in opt-in code (`Tests/Platform/`, `Tests/XCUI/`, `Sources/FabricTestDriver/`) and
is listed below by its key with the same decision; lint L41 checks all three. A new one needs the product owner's
decision and a line here.

- `Sources/FabricTestDriver/Capture/ScreenRecordingCheck.swift:requestListing`: product owner 2026-11-09, the owner's
  one-time Screen Recording request.
- `Sources/FabricTestDriver/Accessibility/AccessibilityTrustCheck.swift:requestListing`: product owner 2026-11-09, the
  owner's one-time Accessibility request (`AXIsProcessTrustedWithOptions` asked to prompt).
- `Sources/FabricTestDriver/Launch/DriverProcess.swift:run`: product owner 2026-11-09, the driver's launch that starts
  those two requests from the owner's setup commands.
- `Sources/FabricTestDriver/Capture/WindowCapture.swift:capture`: product owner 2026-11-09, GlassScreenCheck's capture
  over ScreenCaptureKit (`ScreenCaptureKitSystem`).
- `Sources/FabricTestDriver/Capture/WindowCapture.swift:listWindows`: product owner 2026-11-09, the listing that finds
  the probe shell's window, only with the grant.
- `Sources/FabricTestDriver/Capture/WindowCapture.swift:capturable`: product owner 2026-11-09, the capture of the
  probe shell's window alone.
- `Sources/FabricTestDriver/Commands/CommandExecutor.swift:perform`: product owner 2026-11-09, the driver's `capture`
  command, which only GlassScreenCheck sends.
