import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing
@testable import FabricPresentation

/// The conversation's trust row in the production window (DESIGN 3.11.8, 3.14.6; `end_to_end_encryption.md` lines 55 to
/// 72): the composer of an encrypted room says when someone's identity changed, until the change is accepted, and when
/// someone has devices they have not verified, until they verify them; the row follows the store's trust as it changes,
/// each change forced in order by one commit of the owning runtime. The oracles are the trust statement read from the
/// store, the row's words and visibility, the inspector and the held message's phase.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ConversationTrustCompositionTests {
    /// `text` without the first-strong and pop isolates (U+2068, U+2069) that set names apart.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// The window's composer surface.
    static func surface(_ open: OpenWindow) -> ComposerSurfaceView {
        open.window.pane.composerSurface
    }

    /// Whether the composer's trust row shows the words of `trust`.
    static func shows(_ trust: ConversationTrust, in open: OpenWindow) -> Bool {
        let row = surface(open).trustRow
        guard let copy = ComposerTrustCopy(trust) else {
            return row.isHidden && !surface(open).fillRows.contains { if case .trust = $0 { true } else { false } }
        }
        return !row.isHidden && surface(open).trustCopy == copy && surface(open).fillRows.contains { if case .trust = $0 { true } else { false } }
    }

    /// The trust statement of the window's first room, read from the store now.
    static func statement(of open: OpenWindow) async -> ConversationTrust {
        await ConversationTrustRead(
            room: SendQueueCompositionTests.room, own: OwnDevice(user: AppScene.me, device: open.account.deviceId, account: open.account.key),
            reader: open.session.surface.readers
        ).current()
    }

    /// Alice's verified identity changed: the composer says so while her change holds the account's message, Review
    /// Devices… on the row opens her profile and accepts nothing, and once Send Anyway accepted her new identity the row
    /// goes and the message is released.
    @Test func theComposerSaysAVerifiedPersonsIdentityChangedUntilTheChangeIsAccepted() async throws {
        // Arrange
        let (open, send, row) = try await HeldMessageCompositionTests.heldMessage()
        var changed = ConversationTrust.quiet
        await open.scene.settle {
            changed = open.window.timeline.model?.trust?.state ?? .quiet
            return !changed.changed.isEmpty && Self.shows(changed, in: open)
        }
        let words = Self.surface(open).trustRow.sentence.stringValue

        // Act
        _ = Self.surface(open).trustReview.sendAction(Self.surface(open).trustReview.action, to: Self.surface(open).trustReview.target)
        await open.scene.settle { open.window.inspector.content == .profile(AppScene.alice) }
        let whileReviewed = try await HeldMessageCompositionTests.item(send.transaction, in: open)
        open.window.pane.perform(.sendAnyway, on: row, in: HeldMessageCompositionTests.key(open))
        let released = await SendQueueCompositionTests.settledItem(send.transaction, in: open) { $0.phase != .blocked(.trustPolicy) }
        await open.scene.settle { Self.shows(.quiet, in: open) }
        let after = await Self.statement(of: open)
        await open.close()

        // Assert
        #expect(changed.changed.map(\.user) == [AppScene.alice])
        #expect(changed.changed.map(\.verified) == [true])
        #expect(words == changed.changed.first.map { L10n.composerTrustIdentityChangedOne(person: $0.name) })
        #expect(whileReviewed?.phase == .blocked(.trustPolicy))
        #expect(released != nil && released != .gone)
        #expect(after == .quiet)
        #expect(Self.surface(open).trustRow.isHidden)
    }

    /// Alice's phone, which she never signed, makes the composer name her; the conversation's own choice of every device
    /// (EI 1.18) silences that, since the phone now gets what is sent; going back to the account's choice names her again.
    /// Each choice arrives in its own commit.
    @Test func aConversationSharingWithEveryDeviceNamesNoUnsignedDevice() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let identity = try SceneCrossSigning.create(for: AppScene.alice)
        let secrets = try (0..<2).map { _ in try OlmAccountSecrets.generate() }
        let laptop = try identity.deviceKeys(try DeviceId("LAPTOP"), secrets: secrets[0], crossSigned: true)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: secrets[1], crossSigned: false)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [encryption]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn)
                try identity.install([laptop, phone], in: &txn)
            }
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let write: (SharingPolicyChange) async throws -> Void = { change in
            _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
                switch change {
                case .account(let policy): try SharingPolicyStore.setAccount(policy, in: &txn)
                case .roomOverride(let room, let policy): try SharingPolicyStore.setOverride(policy, room: room, in: &txn)
                case .clearRoomOverride(let room): try SharingPolicyStore.clearOverride(room: room, in: &txn)
                }
            }
        }
        await open.scene.settle { (open.window.timeline.model?.trust?.state ?? .quiet).unsigned.map(\.devices) == [1] }
        let named = await Self.statement(of: open)

        // Act
        try await write(.roomOverride(SendQueueCompositionTests.room, .allDevices))
        await open.scene.settle { Self.shows(.quiet, in: open) && open.window.timeline.model?.trust?.state == .quiet }
        let everyDevice = await Self.statement(of: open)
        try await write(.clearRoomOverride(SendQueueCompositionTests.room))
        await open.scene.settle { (open.window.timeline.model?.trust?.state ?? .quiet).unsigned.map(\.devices) == [1] }
        let followsAccount = await Self.statement(of: open)
        await open.close()

        // Assert
        #expect(named.unsigned.map(\.user) == [AppScene.alice])
        #expect(everyDevice == .quiet)
        #expect(followsAccount.unsigned.map(\.devices) == [1])
    }

    /// Alice's signed laptop says nothing; her phone, which she never signed, makes the composer say she has a device she
    /// has not verified, with Show Devices… beside it; a tablet she never signed makes it two; once she signs both, the
    /// row goes. Each device and each signature arrives in its own commit, in that order.
    @Test func devicesAliceNeverSignedAreNamedUntilSheSignsThem() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let identity = try SceneCrossSigning.create(for: AppScene.alice)
        let secrets = try (0..<3).map { _ in try OlmAccountSecrets.generate() }
        let laptop = try identity.deviceKeys(try DeviceId("LAPTOP"), secrets: secrets[0], crossSigned: true)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: secrets[1], crossSigned: false)
        let tablet = try identity.deviceKeys(try DeviceId("TABLET"), secrets: secrets[2], crossSigned: false)
        let signedPhone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: secrets[1], crossSigned: true)
        let signedTablet = try identity.deviceKeys(try DeviceId("TABLET"), secrets: secrets[2], crossSigned: true)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [encryption]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn)
                try identity.install([laptop], in: &txn)
            }
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let install: ([DeviceKeysObject]) async throws -> Void = { devices in
            _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
                try identity.install(devices, in: &txn)
            }
        }

        // Act
        let signedOnly = await Self.statement(of: open)
        let quietAtFirst = Self.shows(.quiet, in: open)
        try await install([phone])
        var one = ConversationTrust.quiet
        await open.scene.settle {
            one = open.window.timeline.model?.trust?.state ?? .quiet
            return one.unsigned.first?.devices == 1 && Self.shows(one, in: open)
        }
        let oneWords = Self.surface(open).trustRow.sentence.stringValue
        let oneLink = Self.surface(open).trustReview.isHidden ? nil : Self.surface(open).trustReview.title
        try await install([tablet])
        var two = ConversationTrust.quiet
        await open.scene.settle {
            two = open.window.timeline.model?.trust?.state ?? .quiet
            return two.unsigned.first?.devices == 2 && Self.shows(two, in: open)
        }
        let twoWords = Self.surface(open).trustRow.sentence.stringValue
        try await install([signedPhone, signedTablet])
        await open.scene.settle { Self.shows(.quiet, in: open) && open.window.timeline.model?.trust?.state == .quiet }
        let signed = await Self.statement(of: open)
        await open.close()

        // Assert
        #expect(signedOnly == .quiet)
        #expect(quietAtFirst)
        #expect(one.unsigned.map(\.user) == [AppScene.alice])
        #expect(one.changed.isEmpty)
        #expect(oneWords == one.unsigned.first.map { L10n.composerTrustUnsignedOne(person: $0.name) })
        #expect(two.unsigned.map(\.devices) == [2])
        #expect(twoWords == two.unsigned.first.map { L10n.composerTrustUnsignedOneMany(person: $0.name, count: 2) })
        #expect(oneLink == "Show Devices…")
        #expect(signed == .quiet)
    }

    /// This Mac not cross-signed by the account's identity (the owner's report 9): the composer of an encrypted conversation
    /// says people whose clients hide messages from unverified devices won't see what is sent here, with Verify This Mac…;
    /// once the identity signs this Mac, the row goes. Each state arrives in its own commit.
    @Test func anUnverifiedMacIsSaidAboveTheBoxUntilTheIdentitySignsIt() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let identity = try SceneCrossSigning.create(for: AppScene.me)
        let secrets = try OlmAccountSecrets.generate()
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [encryption]])
        await open.waitUntilOwned()
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        let quietAtFirst = await Self.statement(of: open)
        let unsignedMac = try identity.deviceKeys(open.account.deviceId, secrets: secrets, crossSigned: false)
        let signedMac = try identity.deviceKeys(open.account.deviceId, secrets: secrets, crossSigned: true)
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let install: ([DeviceKeysObject]) async throws -> Void = { devices in
            _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
                try identity.install(devices, in: &txn)
            }
        }

        // Act
        try await install([unsignedMac])
        var unverified = ConversationTrust.quiet
        await open.scene.settle {
            unverified = open.window.timeline.model?.trust?.state ?? .quiet
            return unverified.thisMacUnverified && Self.shows(unverified, in: open)
        }
        let words = Self.plain(Self.surface(open).trustRow.sentence.stringValue)
        let link = Self.surface(open).trustReview.isHidden ? nil : Self.surface(open).trustReview.title
        try await install([signedMac])
        await open.scene.settle { Self.shows(.quiet, in: open) && open.window.timeline.model?.trust?.state == .quiet }
        let signed = await Self.statement(of: open)
        await open.close()

        // Assert
        #expect(quietAtFirst == .quiet)
        #expect(unverified.thisMacUnverified)
        #expect(words == Self.plain(L10n.composerTrustThisMacUnverified()))
        #expect(link == L10n.timelineVerifyThisMac())
        #expect(signed == .quiet)
    }

    /// Alice's server lists a phone of hers wrongly (EI 1.14): the composer says she has a device that cannot read what is
    /// sent, with no button; the account's choice of every device leaves the sentence, since the phone gets no key under
    /// any choice; once an answer lists nothing wrongly, the row goes. Each state arrives in its own commit.
    @Test func aDeviceListedWronglyIsSaidEvenUnderEveryDeviceUntilAnAnswerListsItRightly() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let identity = try SceneCrossSigning.create(for: AppScene.alice)
        let laptop = try identity.deviceKeys(try DeviceId("LAPTOP"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [encryption]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn)
                try identity.install([laptop], in: &txn)
            }
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let alice = AppScene.alice
        let listed: ([WrongListing]) async throws -> Void = { listings in
            _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
                try WrongListingStore.replace(listings, of: alice, nid: try txn.intern(alice), in: &txn)
            }
        }
        let quietAtFirst = await Self.statement(of: open)

        // Act
        try await listed([WrongListing(device: "PHONE", refusal: .deviceMismatch)])
        var wrong = ConversationTrust.quiet
        await open.scene.settle {
            wrong = open.window.timeline.model?.trust?.state ?? .quiet
            return wrong.wronglyListed.map(\.devices) == [1] && Self.shows(wrong, in: open)
        }
        let words = Self.surface(open).trustRow.sentence.stringValue
        let offersReview = !Self.surface(open).trustReview.isHidden
        _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
            try SharingPolicyStore.setAccount(.allDevices, in: &txn)
        }
        let underEveryDevice = await Self.statement(of: open)
        await open.scene.settle { open.window.timeline.model?.trust?.state == underEveryDevice && Self.shows(underEveryDevice, in: open) }
        let wordsUnderEveryDevice = Self.surface(open).trustRow.sentence.stringValue
        try await listed([])
        await open.scene.settle { open.window.timeline.model?.trust?.state == .quiet && Self.shows(.quiet, in: open) }
        let answered = await Self.statement(of: open)
        await open.close()

        // Assert
        #expect(quietAtFirst == .quiet)
        #expect(wrong.wronglyListed.map(\.user) == [alice])
        #expect(wrong.unsigned.isEmpty)
        #expect(words == wrong.wronglyListed.first.map { L10n.composerTrustWronglyListedOne(person: $0.name) })
        #expect(!offersReview)
        #expect(underEveryDevice.wronglyListed.map(\.devices) == [1])
        #expect(wordsUnderEveryDevice == words)
        #expect(answered == .quiet)
    }

    /// The one line about Alice's phone, which she never signed, closes with its close control and stays closed when the
    /// person opens another conversation and comes back (this Mac remembers the phone with the closed line); a tablet she
    /// never signed brings it back, naming her two devices.
    @Test func aClosedLineStaysClosedUntilAnotherUnverifiedDeviceAppears() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let identity = try SceneCrossSigning.create(for: AppScene.alice)
        let secrets = try (0..<3).map { _ in try OlmAccountSecrets.generate() }
        let laptop = try identity.deviceKeys(try DeviceId("LAPTOP"), secrets: secrets[0], crossSigned: true)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: secrets[1], crossSigned: false)
        let tablet = try identity.deviceKeys(try DeviceId("TABLET"), secrets: secrets[2], crossSigned: false)
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, state: [0: [encryption]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn)
                try identity.install([laptop, phone], in: &txn)
            }
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        await open.scene.settle { Self.surface(open).trustCopy?.closable == true && !Self.surface(open).trustRow.isHidden }
        let shownWords = Self.surface(open).trustRow.sentence.stringValue

        // Act
        let close = Self.surface(open).trustClose
        _ = close.sendAction(close.action, to: close.target)
        let hiddenAtOnce = !Self.surface(open).fillRows.contains { if case .trust = $0 { true } else { false } }
        try await open.showRoomWithRows(open.rooms[1])
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        await open.scene.settle { open.window.timeline.model?.trust?.state.unsigned.isEmpty == false }
        let hiddenAfterComingBack = Self.surface(open).trustRow.isHidden
        _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
            try identity.install([tablet], in: &txn)
        }
        await open.scene.settle { !Self.surface(open).trustRow.isHidden && Self.surface(open).trustCopy?.closable == true }
        let returnedWords = Self.surface(open).trustRow.sentence.stringValue
        await open.close()

        // Assert
        let plain: (String) -> String = { $0.filter { $0 != "\u{2068}" && $0 != "\u{2069}" } }
        #expect(plain(shownWords).hasSuffix(" has a device they haven't verified"), "\(shownWords)")
        #expect(hiddenAtOnce)
        #expect(hiddenAfterComingBack)
        #expect(plain(returnedWords).hasSuffix(" has 2 devices they haven't verified"), "\(returnedWords)")
    }

    /// In a small conversation, Show Devices… on the line opens the Members tab listing only Alice, her row naming the
    /// phone she never signed, under the line that says only she can verify it.
    @Test func showDevicesOnTheLineListsThePeopleWithTheirDevices() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let identity = try SceneCrossSigning.create(for: AppScene.alice)
        let secrets = try (0..<2).map { _ in try OlmAccountSecrets.generate() }
        let laptop = try identity.deviceKeys(try DeviceId("LAPTOP"), secrets: secrets[0], crossSigned: true)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: secrets[1], crossSigned: false)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [encryption]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn)
                try identity.install([laptop, phone], in: &txn)
            }
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        await open.scene.settle { Self.surface(open).trustCopy?.closable == true && !Self.surface(open).trustReview.isHidden }
        let link = Self.surface(open).trustReview

        // Act
        _ = link.sendAction(link.action, to: link.target)
        await open.scene.settle {
            open.window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == AppScene.alice } == true
        }
        let listed = open.window.details.feed?.shown
        await open.close()

        // Assert
        #expect(link.title == "Show Devices…")
        #expect(listed?.filtered == true)
        #expect(listed?.rows.first == .filterLine)
        #expect(listed?.groups.flatMap(\.members).map(\.id) == [AppScene.alice])
        #expect(listed?.groups.flatMap(\.members).first?.role.map(Self.plain) == "Not verified: PHONE")
    }

    /// A conversation of more than ten people says nothing above the box of a device Alice never signed (someone nearly
    /// always has such a device there, so the line would stand in nearly every conversation), and its Members tab names
    /// her and the phone: the silence above the box holds only while the tab says it, and this fails if it stops.
    @Test func aConversationOfMoreThanTenPeopleSaysNothingAboveTheBoxAndItsMembersTabNamesThePeople() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let members = try (1...10).map { index in
            let user = try UserId("@member\(index):fabric.test")
            return SceneState(type: "m.room.member", content: #"{"membership":"join"}"#, sender: user, stateKey: user.rawValue)
        }
        let identity = try SceneCrossSigning.create(for: AppScene.alice)
        let secrets = try (0..<2).map { _ in try OlmAccountSecrets.generate() }
        let laptop = try identity.deviceKeys(try DeviceId("LAPTOP"), secrets: secrets[0], crossSigned: true)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: secrets[1], crossSigned: false)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [encryption] + members]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn)
                try identity.install([laptop, phone], in: &txn)
            }
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(SendQueueCompositionTests.room)

        // Act
        let statement = await Self.statement(of: open)
        await open.scene.settle { open.window.timeline.model?.trust?.state.unverifiedPeople.isEmpty == false }
        let shown = Self.shows(.quiet, in: open)
        open.window.showMembers(withUnverifiedDevices: statement.unverifiedPeople.map(\.user))
        await open.scene.settle {
            open.window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == AppScene.alice } == true
        }
        let listed = open.window.details.feed?.shown
        await open.close()

        // Assert
        #expect(statement.unsigned.isEmpty)
        #expect(statement.unverifiedPeople.map(\.user) == [AppScene.alice])
        #expect(shown)
        #expect(listed?.filtered == true)
        #expect(listed?.groups.flatMap(\.members).map(\.id) == [AppScene.alice])
        #expect(listed?.groups.flatMap(\.members).first?.unverifiedDevices == ["PHONE"])
        #expect(listed?.groups.flatMap(\.members).first?.role.map(Self.plain) == "Not verified: PHONE")
    }

    /// Alice's server fails the device query: the composer says Fabric could not get her devices and that it keeps
    /// asking, with no button; once a query answers for her, the row goes. Each state arrives in its own commit.
    @Test func aPersonWhoseDevicesCouldNotBeReadIsSaidUntilHerServerAnswers() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [encryption]])
        await open.waitUntilOwned()
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let alice = AppScene.alice
        let answer: (Bool) async throws -> Void = { failed in
            _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
                _ = try TrackedUserStore.track(alice, nid: try txn.intern(alice), in: &txn)
                _ = try TrackedUserStore.markDirty(alice, nid: try txn.intern(alice), in: &txn)
                for query in try TrackedUserStore.pendingQueries(limit: 10, in: txn) where query.user == alice {
                    if failed {
                        try TrackedUserStore.recordFailure(query, in: &txn)
                    } else {
                        _ = try TrackedUserStore.recordQueried(query, validation: .never, in: &txn)
                    }
                }
            }
        }

        // Act
        try await answer(true)
        var failing = ConversationTrust.quiet
        await open.scene.settle {
            failing = open.window.timeline.model?.trust?.state ?? .quiet
            return failing.unreadDevices.map(\.user) == [alice] && Self.shows(failing, in: open)
        }
        let words = Self.surface(open).trustRow.sentence.stringValue
        let offersReview = !Self.surface(open).trustReview.isHidden
        try await answer(false)
        await open.scene.settle { open.window.timeline.model?.trust?.state == .quiet && Self.shows(.quiet, in: open) }
        let answered = await Self.statement(of: open)
        await open.close()

        // Assert
        #expect(failing.unreadDevices.map(\.user) == [alice])
        #expect(words == failing.unreadDevices.first.map { L10n.composerTrustUnreadDevicesOne(person: $0.name) })
        #expect(!offersReview)
        #expect(answered == .quiet)
    }
}
