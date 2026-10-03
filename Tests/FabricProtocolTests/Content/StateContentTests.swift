import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

extension FabricProtocolSuite {
    /// State and account-data contents: open enums, unknown members and keyed maps.
    @Suite struct StateContentTests {
        /// Decodes `text` as the content of an event of `type`.
        private func content(_ type: String, _ text: String) throws -> EventContent {
            let result = EventContent.decode(type: try EventType(type), from: try Support.parse(text))
            guard case .valid(let content, _) = result else {
                throw SupportError.unreadableOutput("\(type) \(text) decoded as \(result)")
            }
            return content
        }

        /// Whether `text` encodes back to the same members after decoding as `type`.
        private func roundTrips(_ type: String, _ text: String) throws -> Bool {
            try Support.normalised(content(type, text).jsonValue()) == Support.normalised(Support.parse(text).value())
        }

        /// Values the specification does not list decode into `unknown` and re-encode verbatim, in every
        /// open enum a state event has.
        @Test func openEnumsKeepUnknownValuesVerbatim() throws {
            // Arrange
            let join = #"{"join_rule":"org.example.vip","allow":[{"type":"org.example.cond","room_id":"!r:a"}]}"#
            let member = #"{"membership":"org.example.visiting"}"#
            let history = #"{"history_visibility":"org.example.secret"}"#
            let guest = #"{"guest_access":"org.example.maybe"}"#
            let encryption = #"{"algorithm":"org.example.crypt","rotation_period_ms":1}"#
            let create = #"{"room_version":"org.example.v13","type":"org.example.room"}"#

            // Act
            let decoded = try [
                content("m.room.join_rules", join), content("m.room.member", member),
                content("m.room.history_visibility", history), content("m.room.guest_access", guest),
                content("m.room.encryption", encryption), content("m.room.create", create),
            ]

            // Assert
            guard case .joinRules(let rules) = decoded[0], case .member(let membership) = decoded[1],
                case .historyVisibility(let visibility) = decoded[2], case .guestAccess(let access) = decoded[3],
                case .roomEncryption(let algorithm) = decoded[4], case .roomCreate(let created) = decoded[5]
            else {
                Issue.record("unexpected cases \(decoded)")
                return
            }
            #expect(rules.joinRule == .unknown("org.example.vip"))
            #expect(rules.allow?.first?.type == .unknown("org.example.cond"))
            #expect(membership.membership == .unknown("org.example.visiting"))
            #expect(visibility.historyVisibility == .unknown("org.example.secret"))
            #expect(access.guestAccess == .unknown("org.example.maybe"))
            #expect(algorithm.algorithm == .unknown("org.example.crypt"))
            #expect(created.roomType == .unknown("org.example.room"))
            let inputs = [
                ("m.room.join_rules", join), ("m.room.member", member), ("m.room.history_visibility", history),
                ("m.room.guest_access", guest), ("m.room.encryption", encryption), ("m.room.create", create),
            ]
            #expect(try inputs.allSatisfy { try roundTrips($0.0, $0.1) })
        }

        /// Power levels keep every level as written: integers written as strings, huge numbers and members
        /// Fabric does not model all survive, because the room version decides what they mean.
        @Test func powerLevelsKeepLevelsAsWritten() throws {
            // Arrange
            let text = """
                {"ban":"50","kick":100,"users_default":0,"events":{"m.room.name":"60"},
                 "users":{"@a:b":9007199254740993},"notifications":{"room":"50"},"org.example.extra":true}
                """

            // Act
            let decoded = try content("m.room.power_levels", text)

            // Assert
            guard case .powerLevels(let levels) = decoded else {
                Issue.record("expected power levels, got \(decoded)")
                return
            }
            #expect(levels.ban == "50")
            #expect(levels.kick == 100)
            #expect(levels.users?["@a:b"] == .number(try JSONNumber("9007199254740993")))
            #expect(levels.extensions["org.example.extra"] == true)
            #expect(try roundTrips("m.room.power_levels", text))
        }

        /// A create content without `room_version` has none, which the room-version rules read as
        /// version 1, and it keeps the predecessor and creators.
        @Test func createContentWithoutRoomVersionHasNone() throws {
            // Arrange
            let text = """
                {"creator":"@a:b","m.federate":false,"predecessor":{"room_id":"!old:b","event_id":"$e:b"},
                 "additional_creators":["@c:b"]}
                """

            // Act
            let decoded = try content("m.room.create", text)

            // Assert
            guard case .roomCreate(let create) = decoded else {
                Issue.record("expected create, got \(decoded)")
                return
            }
            #expect(create.roomVersion == nil)
            #expect(create.federate == false)
            #expect(create.predecessor?.roomId.rawValue == "!old:b")
            #expect(create.additionalCreators?.map(\.rawValue) == ["@c:b"])
            #expect(try roundTrips("m.room.create", text))
        }

        /// An empty content removes a space child, so it decodes with no `via` instead of failing, and a
        /// `null` display name stays as sent.
        @Test func emptyAndNullMembersDecodeAsAbsent() throws {
            // Arrange
            let child = "{}"
            let member = #"{"membership":"join","displayname":null,"avatar_url":null}"#

            // Act
            let space = try content("m.space.child", child)
            let joined = try content("m.room.member", member)

            // Assert
            guard case .spaceChild(let spaceChild) = space, case .member(let memberContent) = joined else {
                Issue.record("unexpected cases \(space) \(joined)")
                return
            }
            #expect(spaceChild.via == nil)
            #expect(memberContent.displayName == nil)
            #expect(memberContent.extensions["displayname"] == .null)
            #expect(try roundTrips("m.room.member", member))
            #expect(try roundTrips("m.space.child", child))
        }

        /// A member of a direct-chat map that is not a user with a list of rooms is not an entry and is kept
        /// beside the entries.
        @Test func directMapKeepsInvalidMembersBesideEntries() throws {
            // Arrange
            let text = #"{"@bob:a":["!r1:a","!r2:a"],"not a user":["!r:a"],"@carol:a":"!r:a"}"#

            // Act
            let decoded = try content("m.direct", text)

            // Assert
            guard case .direct(let direct) = decoded else {
                Issue.record("expected direct, got \(decoded)")
                return
            }
            #expect(direct.chats.map(\.userId.rawValue) == ["@bob:a"])
            #expect(direct.chats[0].roomIds.map(\.rawValue) == ["!r1:a", "!r2:a"])
            #expect(direct.extensions.keys.map(\.rawValue) == ["not a user", "@carol:a"])
            #expect(try roundTrips("m.direct", text))
        }

        /// Receipts decode per event, per type and per user with their thread and timestamp, and anything
        /// that is not a receipt is kept.
        @Test func receiptsDecodeByEventTypeAndUser() throws {
            // Arrange
            let text = """
                {"$e1:a":{"m.read":{"@a:b":{"ts":5,"thread_id":"main"}},"m.read.private":{"@c:d":{"ts":6}},
                          "org.example.type":{"@a:b":{}}},
                 "not an event":{"m.read":{}},"$e2:a":"oops"}
                """

            // Act
            let decoded = try content("m.receipt", text)

            // Assert
            guard case .receipt(let receipts) = decoded else {
                Issue.record("expected receipt, got \(decoded)")
                return
            }
            #expect(receipts.events.map(\.eventId.rawValue) == ["$e1:a"])
            let groups = receipts.events[0].receipts
            #expect(groups.map(\.type) == [.read, .readPrivate, .unknown("org.example.type")])
            #expect(groups[0].users[0].timestamp == 5)
            #expect(groups[0].users[0].threadId == "main")
            #expect(groups[1].users[0].threadId == nil)
            #expect(receipts.extensions.keys.map(\.rawValue) == ["not an event", "$e2:a"])
            #expect(try roundTrips("m.receipt", text))
        }

        /// Tags keep their order values as written and their user-defined names, and the ignore list keeps
        /// every ignored user.
        @Test func tagsAndIgnoredUsersKeepEveryEntry() throws {
            // Arrange
            let tags = #"{"tags":{"m.favourite":{"order":0.25},"u.work":{"order":1},"m.lowpriority":{}}}"#
            let ignored = #"{"ignored_users":{"@spam:a":{},"@more:b":{"reason":"rude"}}}"#

            // Act
            let tagContent = try content("m.tag", tags)
            let ignoredContent = try content("m.ignored_user_list", ignored)

            // Assert
            guard case .tag(let tag) = tagContent, case .ignoredUserList(let list) = ignoredContent else {
                Issue.record("unexpected cases \(tagContent) \(ignoredContent)")
                return
            }
            #expect(tag.tags?.map(\.name) == [.favourite, .unknown("u.work"), .lowPriority])
            #expect(tag.tags?[0].orderValue == 0.25)
            #expect(tag.tags?[2].order == nil)
            #expect(list.ignoredUsers.map(\.userId.rawValue) == ["@spam:a", "@more:b"])
            #expect(try roundTrips("m.tag", tags))
            #expect(try roundTrips("m.ignored_user_list", ignored))
        }

        /// An image pack keeps its images in order under their shortcodes, and a policy rule with a
        /// recommendation Fabric does not know keeps it.
        @Test func imagePackAndPolicyRuleKeepOrderAndUnknownValues() throws {
            // Arrange
            let pack = """
                {"images":{"wave":{"url":"mxc://a/w","body":"wave"},"smile":{"url":"mxc://a/s","info":{"w":8,"h":8}}},
                 "pack":{"display_name":"Fun","usage":["emoticon","org.example.use"]}}
                """
            let rule = #"{"entity":"@bad:a","recommendation":"org.matrix.mjolnir.ban","reason":"spam"}"#

            // Act
            let packContent = try content("m.room.image_pack", pack)
            let ruleContent = try content("m.policy.rule.user", rule)

            // Assert
            guard case .imagePack(let imagePack) = packContent, case .policyRule(let target, let policy) = ruleContent
            else {
                Issue.record("unexpected cases \(packContent) \(ruleContent)")
                return
            }
            #expect(imagePack.images.map(\.shortcode) == ["wave", "smile"])
            #expect(imagePack.pack?.usage == [.emoticon, .unknown("org.example.use")])
            #expect(target == .user)
            #expect(policy.recommendation == .unknown("org.matrix.mjolnir.ban"))
            #expect(try roundTrips("m.room.image_pack", pack))
            #expect(try roundTrips("m.policy.rule.user", rule))
        }
    }
}
