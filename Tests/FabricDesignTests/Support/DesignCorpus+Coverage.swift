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

/// Who owns a corpus part the corpus does not make yet: one case for each line W14.17 routed to a package outside it
/// (`.build/run17/elsewhere.jsonl`). Each names the package that builds what the part needs (`package`) and the PLAN row
/// that adds the part to the corpus (`builtInto`). G-SERVER-FORK, G-PEER-SAS and G-FRESHNESS have landed on develop;
/// W14.17 seeds none of their parts, and PLAN row W14.17b adds them (CR-W14-63). The parts only a window row can draw
/// wait for that row.
enum CorpusOwner: String, Sendable, CaseIterable {
    /// Rows 2, 15 and 16's parts that need a peer to run SAS verification with the v2 MAC over its device and master keys
    /// and to hold a Megolm session's key back and share it later. G-PEER-SAS gave `InProcessPeer` both (develop
    /// b147f5d9c); the corpus's peers do neither yet.
    case peerGaps = "F-PEER SAS and held keys"
    /// The parts that need G-SERVER-FORK's worlds and routes (develop a22ba4de1): `DesignCorpusTemplate` on
    /// `MemoryHomeserver.fork` and `ServerModel.fork` with row 20's large account, and rows 3, 4, 12 and 14's typing,
    /// redaction, upgrade, knock and room version through the model's routes. Of those routes the corpus uses only the
    /// tags API so far (rows 10 and 19).
    case testServerForkAndRoutes = "FabricTestServer fork and routes"
    /// Row 17's offline line and row 19's health read from the freshness board. G-FRESHNESS feeds the board from sync
    /// (develop 5250ee390), so the window's lists read live, catching up and offline; the corpus renders neither yet.
    case freshnessBoard = "freshness board"
    /// W14.3's `RoomActions.setTag(_:order:)`, Fabric's action for a user tag.
    case setTag = "W14.3 setTag"
    /// W14.4's server-trouble state: the grey triangle of a joined room whose server fails.
    case serverTrouble = "W14.4 server trouble"
    /// Row 17's upload progress drawn in the window. G-UPLOAD-PROGRESS gives the window's send echoes the live count of
    /// FabricNet's `TransferProgressBoard` (develop cb63d2fe2) and draws nothing; the window writes nothing under an
    /// uploading echo (Slack's quiet sending look). The media's progress bar [C42] (W14.5) and the composer's upload pill [C56] (W14.7) draw
    /// the count, so the part is owed to those rows, whose renders read it from the corpus's paced upload (CR-W14-63
    /// (15)).
    case uploadProgress = "upload progress in the window"

    /// The package that builds what the part waits for: a direct package the orchestrator started on 2026-11-07, or
    /// the wave 14 rows that draw the window's part.
    var package: String {
        switch self {
        case .peerGaps: "G-PEER-SAS"
        case .testServerForkAndRoutes: "G-SERVER-FORK"
        case .freshnessBoard: "G-FRESHNESS"
        case .uploadProgress: "W14.5 and W14.7"
        case .setTag: "W14.3"
        case .serverTrouble: "W14.4"
        }
    }

    /// The PLAN row that adds the part to the corpus once `package` lands: W14.17b for the G packages' parts, the
    /// window's own rows for the parts a wave 14 row draws.
    var builtInto: String {
        switch self {
        case .peerGaps, .testServerForkAndRoutes, .freshnessBoard: "W14.17b"
        case .uploadProgress: "W14.5 and W14.7"
        case .setTag: "W14.3"
        case .serverTrouble: "W14.4"
        }
    }
}

/// The self-test renders of DESIGN.md 5.2's 24 rows (PLAN W14.17's "Renders"): the rows `CorpusRowRenders` and
/// `CorpusStateRenders` render, the rows rendered from scenes of their own (`sceneRows`), and what PLAN row W14.17b still
/// owes of each row, by name, once the template or the state it waits for gives it something to draw (CR-W14-63).
/// Every row is rendered, owed to W14.17b, or both. What today's window does not draw is owed to the surface rows that draw it, whose renders read it from the
/// corpus, never to W14.17b (CR-W14-63 (15)): row 16's identity-change band [C47] (W14.5) and paused bar (W14.7), row
/// 17's upload bar [C42] (W14.5) and pill [C56] (W14.7), and row 23's call capsule and in-call toolbar item [S25]
/// (W14.12, the item in W14.3's toolbar).
enum CorpusRenderCoverage {
    /// The renders W14.17b still owes, by row. Row 16's blocked send is `CorpusRowRenders`' `row-16-blocked-send`;
    /// row 19's "This Mac isn't verified" and notifications line and row 21's sign-in states are `CorpusSceneRenders`';
    /// row 23's call window is `CallCorpusRenders`' `row23-call-window`.
    static let owedToW1417b: [CorpusRow: [String]] = [
        .delays: ["the gap row after the transport failure"],
        .health: ["the catch-up"],
        .largeAccount: ["the list and the rail at scale (set H)", "the skeleton segments"],
    ]

    /// The rows rendered from scenes of their own: row 19's unverified Mac and notifications line and row 21's sign-in
    /// variants (`CorpusSceneRenders`), and row 23's call window (`CallCorpusRenders`).
    static let sceneRows: [CorpusRow] = [.health, .signInVariants, .calls]
}
