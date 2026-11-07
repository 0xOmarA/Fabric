import FabricTestHarness

/// How the corpus covers each part of DESIGN.md 5.2's 24 rows (`RowPart`): the shared corpus makes it beside Noor's
/// other rows, a scene of its own makes it, or a package outside W14.17 owes it. `designCorpusSeedsEveryListedState`
/// reads this part by part: its coverage case checks that every row has parts and every part is covered one of the three
/// ways, and each group case checks that the corpus recorded exactly the shared parts of what it seeded
/// (`CorpusManifest.parts`), so a part listed as made that no step makes fails the group that seeds its row.
extension RowPart {
    /// How the part is covered.
    var coverage: PartCoverage {
        switch self {
        case .aliceVerifiedBySAS, .priyaVerified, .lateKey: .owed(.peerGaps)
        case .bobTyping, .designReviewUndoAndRemoval, .upgradeRoute, .knockRoomVersionAndKnock, .largeAccount, .largeAccountTemplate:
            .owed(.testServerForkAndRoutes)
        case .userTagThroughFabric: .owed(.setTag)
        case .uploadProgressDrawn: .owed(.uploadProgress)
        case .offlineLine, .healthFromFreshness: .owed(.freshnessBoard)
        case .federationRoomTrouble: .owed(.serverTrouble)
        case .notificationsDenied: .ownScene(.deniedPresenter)
        case .macNotVerified: .ownScene(.unverifiedMac)
        case .passwordSignIn: .ownScene(.signIn(.password))
        case .oauthSignIn: .ownScene(.signIn(.oauth))
        case .singleSignOn: .ownScene(.signIn(.singleSignOn))
        case .tokenRegistration: .ownScene(.signIn(.tokenRegistration))
        case .guestSignIn, .guestRoom: .ownScene(.guest)
        default: .shared
        }
    }

    /// The part of row 4 that makes a Design Review part (`DesignCorpus.seed(parts:)` seeds row 4 by these), nil for the
    /// other rows' parts.
    var designReviewPart: DesignReviewPart? {
        switch self {
        case .designReviewConversation: .conversation
        case .designReviewThread, .designReviewReactions, .designReviewEdits, .designReviewRichReply, .designReviewMention, .designReviewCodeBlock,
            .designReviewRoomMention, .designReviewEmojiOnly, .designReviewLocation, .designReviewPins, .designReviewSecondDevice, .designReviewUndoAndRemoval:
            .relations
        case .designReviewPhotos, .designReviewPDF, .designReviewAudio, .designReviewBenImage: .files
        default: nil
        }
    }

    /// The shared parts a corpus seeding `selection` makes: every shared part of each selected row, and of row 4 only
    /// those of the selected Design Review parts.
    static func shared(in selection: CorpusSelection) -> Set<RowPart> {
        Set(allCases.filter { part in
            guard part.coverage == .shared, selection.rows.contains(part.row) else {
                return false
            }
            return part.designReviewPart.map(selection.designReview.contains) ?? true
        })
    }

    /// The parts `scene` makes.
    static func made(in scene: CorpusScene) -> Set<RowPart> {
        Set(allCases.filter { $0.coverage == .ownScene(scene) })
    }
}

/// How one part of a corpus row is covered.
enum PartCoverage: Sendable, Equatable {
    /// The shared corpus makes it (`DesignCorpus.seed`), and the group of `designCorpusSeedsEveryListedState` that seeds
    /// its row sees it recorded.
    case shared
    /// A scene of its own makes it, whose test checks the parts it recorded.
    case ownScene(CorpusScene)
    /// It waits on its owner, a package outside W14.17.
    case owed(CorpusOwner)
}

/// A scene of its own that makes corpus parts, with the test that checks them.
enum CorpusScene: Sendable, Hashable {
    /// Row 24's guest and row 21's guest sign-in: `designCorpusSeedsTheGuestRowInItsOwnScene`.
    case guest
    /// Row 19's notifications not authorized, on the denied presenter: `deniedPresenterSelectsTheNotificationsLine`,
    /// which checks the window's line rather than a manifest.
    case deniedPresenter
    /// Row 19's "This Mac isn't verified": Noor's identity published by another of her devices before Fabric signs in,
    /// `designCorpusSeedsTheUnverifiedMacInItsOwnScene`.
    case unverifiedMac
    /// One of row 21's sign-in variants: `designCorpusSeedsEachSignInVariantInItsOwnScene`.
    case signIn(SignInVariant)
}

/// Row 21's sign-in variants, each in a scene of its own (the guest is row 24's scene).
enum SignInVariant: String, Sendable, Hashable, CaseIterable, CustomStringConvertible {
    /// A password on the server's sign-in form.
    case password
    /// OAuth 2.0 native (`oauth: .native`) through the scripted browser.
    case oauth
    /// Single sign-on with the providers' pictures.
    case singleSignOn
    /// Registration with a token through the model's `m.login.registration_token` stage.
    case tokenRegistration

    /// The part the variant makes.
    var part: RowPart {
        switch self {
        case .password: .passwordSignIn
        case .oauth: .oauthSignIn
        case .singleSignOn: .singleSignOn
        case .tokenRegistration: .tokenRegistration
        }
    }

    /// The variant's name in render keys and test reports.
    var description: String { rawValue }
}

/// Who owns a corpus part the in-process worlds or the window cannot make yet: one case for each line W14.17 routed
/// to a package outside it (`.build/run17/elsewhere.jsonl`). Each names the package that builds what the corpus waits
/// for (`package`); once the four G packages land, PLAN row W14.17b adds their parts to the corpus (CR-W14-63).
enum CorpusOwner: String, Sendable, CaseIterable {
    /// F-PEER's peer gaps: `InProcessPeer` publishes cross-signing identities (and replaces them, a reset) and sends
    /// to-device messages in the clear, but runs no SAS verification with the v2 MAC over its device and master keys,
    /// and always shares a Megolm session's key before its first message, so it cannot hold one back and share it
    /// later.
    case peerGaps = "F-PEER SAS and held keys"
    /// The FabricTestServer fork and routes line: `MemoryHomeserver.fork` and `ServerModel.fork` for
    /// `DesignCorpusTemplate`, and `ServerModel` routes for redaction, typing, knocking, upgrades and `createRoom`'s
    /// `room_version`.
    case testServerForkAndRoutes = "FabricTestServer fork and routes"
    /// The freshness-board line: the runtime never feeds `FreshnessBoard`, so no list or timeline reports catching up or
    /// offline, and nothing the window selects from the board can be seen.
    case freshnessBoard = "freshness board"
    /// W14.3's `RoomActions.setTag(_:order:)`, Fabric's action for a user tag.
    case setTag = "W14.3 setTag"
    /// W14.4's server-trouble state: the grey triangle of a joined room whose server fails.
    case serverTrouble = "W14.4 server trouble"
    /// The upload-progress line: FabricNet's `TransferProgressBoard` counts an upload's bytes, but no window model
    /// subscribes to it, so the media's progress bar [C42] (W14.5) and the composer's upload pill [C56] (W14.7) have no
    /// live figure to draw; the window shows the uploading row's "Sending…" only.
    case uploadProgress = "upload progress in the window"

    /// The package that builds what the part waits for: a direct package the orchestrator started on 2026-11-07, or
    /// the wave 14 row that owns the window's part.
    var package: String {
        switch self {
        case .peerGaps: "G-PEER-SAS"
        case .testServerForkAndRoutes: "G-SERVER-FORK"
        case .freshnessBoard: "G-FRESHNESS"
        case .uploadProgress: "G-UPLOAD-PROGRESS"
        case .setTag: "W14.3"
        case .serverTrouble: "W14.4"
        }
    }

    /// The PLAN row that adds the part to the corpus once `package` lands: W14.17b for the G packages' parts, the
    /// window's own row for the parts a wave 14 row draws.
    var builtInto: String {
        switch self {
        case .peerGaps, .testServerForkAndRoutes, .freshnessBoard, .uploadProgress: "W14.17b"
        case .setTag: "W14.3"
        case .serverTrouble: "W14.4"
        }
    }
}

/// The self-test renders of DESIGN.md 5.2's 24 rows (PLAN W14.17's "Renders"): the rows `CorpusRowRenders` and
/// `CorpusStateRenders` render, and what PLAN row W14.17b renders of each row, by name, once the scenes, the template or
/// the G packages it waits for give it the state to draw (CR-W14-63). Every row is rendered here, owed to W14.17b, or
/// both.
enum CorpusRenderCoverage {
    /// The renders W14.17b owes, by row.
    static let owedToW1417b: [CorpusRow: [String]] = [
        .priyaDirect: ["the identity-change band [C47]", "the blocked send", "the paused bar"],
        .delays: ["the gap row after the transport failure", "the upload bar [C42] and pill [C56] (G-UPLOAD-PROGRESS)"],
        .health: ["This Mac isn't verified", "the notifications line", "the catch-up"],
        .largeAccount: ["the list and the rail at scale (set H)", "the skeleton segments"],
        .signInVariants: ["the sign-in and first-run states [S22] [S23] for password, OAuth, single sign-on with the providers' pictures and token registration"],
        .calls: ["the call window", "the call capsule", "the in-call toolbar item [S25]"],
    ]
}
