import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNet
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What the server advertises, read through the app as it ships (CR-W14-15, owner decision 15; the proxy pass of DESIGN.md
/// 3.29.11's `everySurfaceOffersOnlyWhatTheServerAndRoomSupport`): the capability server's listener shows Fabric's
/// requests tuwunel as it is, under the `spec-minimum` profile, and as an older server (the `older-server` profile:
/// `/versions` lists v1.1 alone, `/capabilities` keeps only what v1.1 defined). The runtime reads `/versions` and
/// `/capabilities` through the listener as it always does, records them, and the window's menus gate on what it
/// recorded. The rooms of versions 1, 7, 8, 10 and 12 and the member without power are the in-process sweep's
/// (`MenuRulesCompositionTests`), which records the same answers in the store.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ServerSupportCapabilityTests {
    /// The capability names the spec defines, which Fabric decodes into their own fields.
    static let specCapabilities: Set<String> = [
        "m.change_password", "m.forget_forced_upon_leave", "m.room_versions", "m.set_displayname", "m.set_avatar_url", "m.3pid_changes",
        "m.get_login_token", "m.profile_fields", "m.account_moderation",
    ]

    /// Alice signs in through the listener showing `server` and opens a conversation with Bob's message. The facts her
    /// account records are what the listener answers Fabric, read without Fabric code: the versions in their order, and
    /// the spec's capabilities the answer names. Jump to Date… (v1.6), in the menu bar and the header's ⋯ menu, is shown
    /// where the answer advertises v1.6 (tuwunel as it is, and under `spec-minimum`, which leaves required fields alone)
    /// and hidden, never shown disabled, where it does not (the older server).
    @Test(arguments: AdvertisedServer.allCases)
    func menusOfferWhatTheServerAdvertises(_ server: AdvertisedServer) async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let listener = scenario.server.listener
            if !server.profiles.isEmpty {
                try await listener.setProfiles(server.profiles, for: .userAgentPrefix(ServerFace.fabricUserAgentPrefix))
            }
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            _ = try await bob.sendText("Agenda", to: room)
            let asFabric = HarnessHTTP(baseURL: listener.url, userAgent: "\(ServerFace.fabricUserAgentPrefix)oracle")
            let versionsAnswer = try await asFabric.send(RawAdminRequest(method: .get, path: "/_matrix/client/versions"))
                .requiring(status: 200..<300, path: "versions")
            let capabilitiesAnswer = try await asFabric.send(RawAdminRequest(method: .get, path: "/_matrix/client/v3/capabilities"), bearer: alice.accessToken)
                .requiring(status: 200..<300, path: "capabilities")
            let advertised = try #require(try JSONSerialization.jsonObject(with: versionsAnswer.body) as? [String: Any])["versions"] as? [String]
            let named = try #require(try JSONSerialization.jsonObject(with: capabilitiesAnswer.body) as? [String: Any])["capabilities"] as? [String: Any]
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(room)
            let readers = session.surface.readers
            var stored = StoredServerFacts.neverRecorded

            // Act
            try await app.settle("the server's facts recorded and taken by the window", untilAsync: {
                stored = (try? await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value) ?? .neverRecorded
                guard case .known = stored.values.versions, case .known = stored.values.capabilities else {
                    return false
                }
                return session.capabilities.current.versions == stored.values.versions
            })
            let window = try app.window
            let inMenuBar = Self.shownItems(of: window.menuBar.menu).contains(FabricMenuAction.jumpToDate.selector)
            let inHeader = window.headerMenu()?.items.contains { !$0.isHidden && $0.action == FabricMenuAction.jumpToDate.selector } == true

            // Assert
            let versions = try #require(advertised)
            let capabilities = Set(try #require(named).keys).intersection(Self.specCapabilities)
            guard case .known(let recordedVersions) = stored.values.versions, case .known(let recordedCapabilities) = stored.values.capabilities else {
                Issue.record("facts \(stored.values)")
                return
            }
            #expect(recordedVersions.versions == versions)
            #expect(Self.names(of: recordedCapabilities) == capabilities)
            switch server {
            case .asIs, .specMinimum:
                #expect(versions.contains("v1.6"), "\(versions)")
                #expect(inMenuBar)
                #expect(inHeader)
            case .olderServer:
                #expect(versions == ProxyProfile.olderServerVersions)
                #expect(capabilities.isSubset(of: Set(ProxyProfile.olderServerCapabilities)), "\(capabilities)")
                #expect(capabilities.contains("m.room_versions"))
                #expect(!inMenuBar)
                #expect(!inHeader)
            }
        }
    }

    /// The actions of every item of `menu` and its submenus that shows once each menu updated, as it opens.
    static func shownItems(of menu: NSMenu) -> Set<Selector> {
        menu.delegate?.menuNeedsUpdate?(menu)
        var shown: Set<Selector> = []
        for item in menu.items where !item.isHidden && !item.isSeparatorItem {
            if let submenu = item.submenu {
                shown.formUnion(shownItems(of: submenu))
            } else if let action = item.action {
                shown.insert(action)
            }
        }
        return shown
    }

    /// The spec's capabilities `capabilities` holds, by name.
    static func names(of capabilities: ServerCapabilities) -> Set<String> {
        let decoded: [(String, Bool)] = [
            ("m.change_password", capabilities.changePassword != nil), ("m.forget_forced_upon_leave", capabilities.forgetForcedUponLeave != nil),
            ("m.room_versions", capabilities.roomVersions != nil), ("m.set_displayname", capabilities.setDisplayName != nil),
            ("m.set_avatar_url", capabilities.setAvatarUrl != nil), ("m.3pid_changes", capabilities.threePidChanges != nil),
            ("m.get_login_token", capabilities.getLoginToken != nil), ("m.profile_fields", capabilities.profileFields != nil),
            ("m.account_moderation", capabilities.accountModeration != nil),
        ]
        return Set(decoded.filter(\.1).map(\.0))
    }
}

/// The server the listener shows Fabric in one case of `ServerSupportCapabilityTests`.
enum AdvertisedServer: String, CaseIterable, Sendable, CustomStringConvertible {
    /// tuwunel as it answers.
    case asIs
    /// Every optional field the spec lets a server omit is omitted (`ProxyProfile.specMinimum`).
    case specMinimum
    /// An older server: v1.1 alone and v1.1's capabilities (`ProxyProfile.olderServer`).
    case olderServer

    /// The listener's profiles for Fabric's requests.
    var profiles: [ProxyProfile] {
        switch self {
        case .asIs: []
        case .specMinimum: [.specMinimum]
        case .olderServer: [.olderServer()]
        }
    }

    /// The name in test results.
    var description: String {
        rawValue
    }
}
