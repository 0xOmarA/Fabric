import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import Testing

@testable import FabricUI

/// The banner of every `DeliveryProblem`: its fix, how loud it is, its sentence, and its agreement with the design.
struct BannerContentTests {
    /// Every delivery problem, with every payload variant that changes what the banner says or offers.
    private static let problems: [DeliveryProblem] = [
        .loginItemNeedsApproval, .agentNotRunning(.noLiveAgent), .agentNotRunning(.registerFailed(code: 1)), .agentOutdated,
        .notificationsNotAuthorized(.notDetermined), .notificationsNotAuthorized(.denied), .notificationsNotAuthorized(.alertsOff),
        .sessionEnded, .sealingKeyUnavailable(.locked), .sealingKeyUnavailable(.denied), .storageUnavailable(.full),
        .storageUnavailable(.unavailable), .storageUnavailable(.corrupt), .storageUnavailable(.readOnly(.first)),
        .storeIntegrity(.retired(.copiedFromAnotherMac)), .storeIntegrity(.retired(.rolledBack(.serverAhead))),
        .storeIntegrity(.keyMissing(.itemAbsent)), .syncStalled, .catchUpKeepsFailing, .serverResponsesUnreadable,
        .resourceLimited(ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: nil), retry: .syncRetrying),
        .ownershipUnavailable, .posterStalled,
    ]

    /// Facts whose only problem is `problem`.
    private static func facts(_ problem: DeliveryProblem) -> BannerFacts {
        BannerFacts(session: .active, delivery: .degraded(problem), connectivity: .online, identity: .verified, now: .now)
    }

    /// Each delivery problem offers the fix that opens the right place.
    @Test func everyDeliveryProblemOffersItsFix() {
        // Arrange
        let problems = Self.problems

        // Act
        let buttons = problems.map { BannerContent(.delivery($0)).button }

        // Assert
        #expect(
            buttons == [
                .openLoginItems, .showSettings(.notifications), .showSettings(.notifications), nil,
                .requestNotificationPermission, .openNotificationPermissionSettings, .openNotificationPermissionSettings,
                .reauthenticate, nil, nil, .showSettings(.storage),
                .showSettings(.storage), .showSettings(.storage), .showSettings(.storage),
                .showSettings(.storage), .showSettings(.storage),
                .showSettings(.storage), nil, nil, nil,
                nil, nil, nil,
            ])
    }

    /// Problems Fabric resolves by itself are waiting banners, the rest ask for attention.
    @Test func selfResolvingProblemsAreWaitingBannersAndTheRestAskForAttention() {
        // Arrange
        let problems = Self.problems

        // Act
        let severities = problems.map { BannerContent(.delivery($0)).severity }

        // Assert
        let waiting: Set<String> = ["agentOutdated", "sealingKeyUnavailable.locked", "sealingKeyUnavailable.denied", "ownershipUnavailable"]
        #expect(severities == problems.map { waiting.contains($0.code) ? .waiting : .attention })
    }

    /// Every problem has a sentence, and problems of different kinds never share one.
    @Test func everyProblemHasASentenceAndKindsNeverShareOne() {
        // Arrange
        let problems = Self.problems

        // Act
        let sentences = problems.map { BannerCopy.text(of: .delivery($0)) }
        let byKind = Dictionary(grouping: zip(problems, sentences), by: { $0.0.rank }).values.map { Set($0.map { $0.1 }) }

        // Assert
        #expect(sentences.allSatisfy { !$0.isEmpty })
        #expect(byKind.reduce(0) { $0 + $1.count } == byKind.reduce(into: Set<String>()) { $0.formUnion($1) }.count)
    }

    /// The button a banner offers agrees with the one action the design gives that banner.
    @Test func bannerButtonsAgreeWithTheDesignedActions() {
        // Arrange
        let selected = Self.problems.compactMap { problem -> HealthBanner? in
            if case .banner(let banner) = HealthBanner.select(Self.facts(problem)) { banner } else { nil }
        }

        // Act
        let verdicts = selected.map { banner -> Bool in
            let button = BannerContent(banner).button
            switch banner.action {
            case .none: return button == nil
            case .reauthenticate: return button == .reauthenticate
            case .reviewRetiredSession: return button == .reviewRetiredSession
            case .retryForward(let id): return button == .retryForward(id)
            case .openSettings(let pane):
                let permissionFixes: [BannerButton?] = [.openLoginItems, .requestNotificationPermission, .openNotificationPermissionSettings]
                return button == .showSettings(pane) || (pane == .notifications && permissionFixes.contains(button))
            }
        }

        // Assert
        #expect(selected.count == Self.problems.count)
        #expect(verdicts.allSatisfy { $0 })
    }

    /// Catching up is progress with its own sentence and never a banner.
    @Test func catchingUpIsProgressAndNeverABanner() {
        // Arrange
        let facts = { (health: DeliveryHealth) in
            BannerFacts(session: .active, delivery: health, connectivity: .online, identity: .verified, now: .now)
        }

        // Act
        let selections = [CatchUpProgress.slowLink, .serverPreparing].map { HealthBanner.select(facts(.catchingUp($0))) }
        let lines = [DeliveryHealth.catchingUp(.slowLink), .catchingUp(.serverPreparing), .healthy, .degraded(.syncStalled)].map {
            BannerCopy.catchUpLine($0)
        }

        // Assert
        #expect(selections == [.none, .none])
        #expect(lines[0] != nil && lines[1] != nil && lines[0] != lines[1])
        #expect(lines[2] == nil && lines[3] == nil)
    }

    /// Every other kind of banner has its fix and its sentence.
    @Test func sessionStorageIdentityAndWaitingBannersHaveTheirFixes() throws {
        // Arrange
        let change = IdentityChange(
            previous: try Ed25519PublicKey(validating: [0x58] + Array(repeating: 0x66, count: 31)), current: try Ed25519PublicKey(validating: [0xd7, 0x5a, 0x98, 0x01, 0x82, 0xb1, 0x0a, 0xb7, 0xd5, 0x4b, 0xfe, 0xd3, 0xc9, 0x64, 0x07, 0x3a, 0x0e, 0xe1, 0x72, 0xf3, 0xda, 0xa6, 0x23, 0x25, 0xaf, 0x02, 0x1a, 0x68, 0xf7, 0x07, 0x51, 0x1a]),
            previousStanding: .verified)
        let banners: [HealthBanner] = [
            .storage(.unavailable(.full)), .storage(.integrity(.keyMissing(.itemAbsent))), .session(.softLoggedOut(.serverRequested)), .session(.deviceRevoked),
            .session(.retired(.storeMissing)), .session(.restricted(.locked)), .session(.unsupportedStage), .offline, .ownershipBlocked,
            .sealingKeyWaiting(.interactionRequired), .openingAccount, .identityChanged(change),
        ]

        // Act
        let contents = banners.map { BannerContent($0) }

        // Assert
        #expect(
            contents.map(\.button) == [
                .showSettings(.storage), .showSettings(.storage), .reauthenticate, .reviewRetiredSession, .reviewRetiredSession, nil, nil, nil, nil, nil,
                nil, .showSettings(.privacyAndSecurity),
            ])
        #expect(contents.map(\.severity.isWaiting) == [false, false, false, false, false, false, false, true, true, true, true, false])
        #expect(Set(banners.map { BannerCopy.text(of: $0) }).count == banners.count)
    }

    /// Every button has its own label.
    @Test func everyButtonHasADistinctLabel() {
        // Arrange
        let buttons: [BannerButton] = [
            .openLoginItems, .requestNotificationPermission, .openNotificationPermissionSettings, .showSettings(.storage),
            .showSettings(.privacyAndSecurity), .showSettings(.notifications), .reauthenticate, .reviewRetiredSession,
        ]

        // Act
        let labels = buttons.map { BannerCopy.label(of: $0) }

        // Assert
        #expect(Set(labels).count == 8)
        #expect(labels.allSatisfy { !$0.isEmpty })
    }
}

extension BannerSeverity {
    /// Whether the banner only waits.
    fileprivate var isWaiting: Bool {
        self == .waiting
    }
}
