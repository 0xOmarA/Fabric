import FabricTestHarness
import Foundation

/// How the corpus covers each part of DESIGN.md 5.2's 24 rows (`RowPart`): the shared corpus makes it beside Noor's
/// other rows, a scene of its own makes it, or a package outside W14.17 owes it. `designCorpusSeedsEveryListedState`
/// reads this part by part: its coverage case checks that every row has parts and every part is covered one of the three
/// ways, and each group case checks that the corpus recorded exactly the shared parts of what it seeded
/// (`CorpusManifest.parts`), so a part listed as made that no step makes fails the group that seeds its row.
extension RowPart {
    /// How the part is covered.
    var coverage: PartCoverage {
        switch self {
        case .userTagThroughFabric: .owed(.setTag)
        case .uploadProgressDrawn: .owed(.uploadProgress)
        case .healthFromFreshness: .ownScene(.catchUp)
        case .federationRoomTrouble: .owed(.serverTrouble)
        case .notificationsDenied: .ownScene(.deniedPresenter)
        case .macNotVerified: .ownScene(.unverifiedMac)
        case .passwordSignIn: .ownScene(.signIn(.password))
        case .oauthSignIn: .ownScene(.signIn(.oauth))
        case .singleSignOn: .ownScene(.signIn(.singleSignOn))
        case .tokenRegistration: .ownScene(.signIn(.tokenRegistration))
        case .guestSignIn, .guestRoom: .ownScene(.guest)
        case .knockRequest: .ownScene(.knock)
        case .largeAccount, .largeAccountTemplate: .ownScene(.largeAccount)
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
    /// Row 14's knock through the directory form, which leaves the form open on "Request sent", so the row's other
    /// renders keep Ask to Join: `designCorpusSeedsTheKnockInItsOwnScene`.
    case knock
    /// Row 20's large account, built once per process into `DesignCorpusTemplate`'s `largeAccount` template and read in a
    /// clone of it: `designCorpusSeedsTheLargeAccountInItsOwnScene`.
    case largeAccount
    /// Row 19's catch-up as the window reads it from the freshness board: a clone of the `catchUp` template, whose Mac
    /// was closed while Release Bot posted 3,204 messages, launched with its syncs held, so its list reads catching up
    /// until the held sync brings the catch-up: `designCorpusSeedsTheCatchUpInItsOwnScene`.
    case catchUp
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
/// (`.build/run17/elsewhere.jsonl`) that is still owed. Each names the package that builds what the part needs
/// (`package`) and the PLAN row that adds the part to the corpus (`builtInto`). W14.17b added the parts of the three G
/// packages: G-SERVER-FORK's (the routes' typing, redaction, upgrade, knock and room version, and the template with row
/// 20), G-PEER-SAS's (Alice and Priya verified by SAS through the window's sheet, row 15's late key) and G-FRESHNESS's
/// (row 17's offline line, row 19's catch-up read from the board). What is left waits for the window rows that draw it.
enum CorpusOwner: String, Sendable, CaseIterable {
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

    /// The package that builds what the part waits for: the wave 14 rows that draw the window's part.
    var package: String {
        switch self {
        case .uploadProgress: "W14.5 and W14.7"
        case .setTag: "W14.3"
        case .serverTrouble: "W14.4"
        }
    }

    /// The PLAN row that adds the part to the corpus once `package` lands: the window's own rows.
    var builtInto: String {
        switch self {
        case .uploadProgress: "W14.5 and W14.7"
        case .setTag: "W14.3"
        case .serverTrouble: "W14.4"
        }
    }
}

/// The self-test renders of DESIGN.md 5.2's 24 rows (PLAN W14.17's and W14.17b's "Renders"): the rows `CorpusRowRenders`
/// and `CorpusStateRenders` render, and the rows rendered from scenes of their own by the tests of `CorpusSceneRenders`
/// and `CallCorpusRenders`, read from those suites' source files, so a render test dropped from its suite drops its rows
/// and its PLAN render. What today's window does not draw is owed to the surface rows that draw it, whose renders read
/// it from the corpus (CR-W14-63 (15)): row 16's identity-change band [C47] (W14.5) and paused bar (W14.7), row 17's
/// upload bar [C42] (W14.5) and pill [C56] (W14.7), and row 23's call capsule and in-call toolbar item [S25] (W14.12,
/// the item in W14.3's toolbar).
enum CorpusRenderCoverage {
    /// The renders PLAN row W14.17b still owes, by row: none.
    static let owedToW1417b: [CorpusRow: [String]] = [:]

    /// The suites whose tests render corpus rows from scenes of their own, by source file under
    /// `Tests/FabricDesignTests/Scene`.
    static let sceneSuiteFiles = ["CorpusSceneRenders.swift", "CallCorpusRenders.swift"]

    /// Each test of those suites with the rows it renders. Every test the files declare is here, and every test here is
    /// declared.
    static let sceneTests: [String: [CorpusRow]] = [
        "rowSeventeenRendersTheGapRowAfterTheTransportFailure": [.delays],
        "rowNineteenRendersThisMacIsNotVerified": [.health],
        "rowNineteenRendersTheNotificationsLine": [.health],
        "rowNineteenRendersTheCatchUp": [.health],
        "rowTwentyRendersTheListAndRailAtScale": [.largeAccount],
        "rowTwentyRendersTheSkeletonSegments": [.largeAccount],
        "rowTwentyOneRendersEachSignInVariant": [.signInVariants],
        "rowTwentyThreeRendersTheCallSurfacesOverAlicesCall": [.calls],
    ]

    /// The self-test renders PLAN row W14.17b names, each with where it is rendered: a scene test by its name, or a case
    /// of `CorpusRowRenders` by its state.
    static let w1417bRenders: [(render: String, at: CorpusRenderSite)] = [
        ("row 16's blocked send", .rowCase("row-16-blocked-send")),
        ("row 17's gap row after the transport failure", .sceneTest("rowSeventeenRendersTheGapRowAfterTheTransportFailure")),
        ("row 19's This Mac isn't verified", .sceneTest("rowNineteenRendersThisMacIsNotVerified")),
        ("row 19's notifications line", .sceneTest("rowNineteenRendersTheNotificationsLine")),
        ("row 19's catch-up", .sceneTest("rowNineteenRendersTheCatchUp")),
        ("row 20's list and rail at scale", .sceneTest("rowTwentyRendersTheListAndRailAtScale")),
        ("row 20's skeleton segments", .sceneTest("rowTwentyRendersTheSkeletonSegments")),
        ("row 21's sign-in states", .sceneTest("rowTwentyOneRendersEachSignInVariant")),
        ("row 23's call window", .sceneTest("rowTwentyThreeRendersTheCallSurfacesOverAlicesCall")),
    ]

    /// The tests the scene suites' source files declare (`@Test` functions), by name.
    static func declaredSceneTests() throws -> Set<String> {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Scene", directoryHint: .isDirectory)
        let test = #/@Test(?:\([^\n]*\))?\s+func\s+([A-Za-z0-9_]+)/#
        var names: Set<String> = []
        for file in sceneSuiteFiles {
            let source = try String(contentsOf: folder.appending(path: file), encoding: .utf8)
            names.formUnion(source.matches(of: test).map { String($0.output.1) })
        }
        return names
    }
}

/// Where a corpus render is rendered.
enum CorpusRenderSite: Sendable, Equatable {
    /// A test of the scene suites, by name.
    case sceneTest(String)
    /// A case of `CorpusRowRenders`, by its state.
    case rowCase(String)
}
