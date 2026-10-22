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
    6. **Same rules as all of Fabric.** Swift with structured concurrency, the performance budgets with Budget tests
       (no cost while no client is connected beyond the measured costs accepted below: one journal row per event for
       an account with an approved app, and a resident agent for a user with background delivery off), typed inputs, outputs and errors, `os.Logger` with Fabric's privacy
       rules, the MCP protocol implemented in house with no Swift package added, and tests that drive the server with
       the official MCP Python SDK against tuwunel and nio through the production composition. The client measurement
       adds one unsafe island file (`ProcessCodeCalls.swift`, BB 1.6), recorded as a change record.

    Settled by the product owner on 2026-10-22 (under the owner's delegation; AA builds each as written here):

    - **On by default, with on-demand syncing: accepted as designed.** Agent access is on by default. With background
      delivery off and the app closed, the agent owns an account only while agent work needs it, and then syncs and
      executes without posting any notification. Its cost is honest: for a user with background delivery off, it
      keeps an agent process resident where there was none (AA-B13), within W13.1's agent budgets. Reason: the owner
      requires the server to be always running, and quitting the app must never stop it. Design note, not part of the
      answer: the same resident agent also exists before the first sign-in and after the last logout
      (`serving(.noAccounts)`), with less to do; AA-B13 measures it beside the delivery-off case.
    - **Grant defaults: accepted as designed.** Encrypted conversations are included in a grant; "Ask before messaging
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
