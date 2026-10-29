import FabricAPI
import FabricCore
import FabricTestTime
import Testing

@testable import FabricUI

/// The room settings and report forms: only real changes are sent, destructive ones ask first, every result is typed.
@MainActor
struct RoomSettingsAndReportTests {
    /// A room of the scenarios.
    nonisolated private static let room = try! RoomId("!lobby:example.org")

    /// The settings the room has before the user edits.
    nonisolated private static let current = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)

    /// The settings with some fields replaced.
    nonisolated private static func edited(
        name: String = "Plans", topic: String = "Weekly", joinRule: RoomJoinRule = .invite, history: RoomHistory = .shared, encrypted: Bool = false
    ) -> RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: .notAllowed)
    }

    /// A form over `gateways`.
    private static func model(_ gateways: ScriptedRoomGateways, time: ManualTimeSource = ManualTimeSource()) -> RoomSettingsModel {
        RoomSettingsModel(room: room, settings: current, editor: gateways, time: time.timeSource)
    }

    /// Only what differs is sent, in a fixed order, and encryption is never switched off.
    @Test func onlyWhatDiffersIsSentInAFixedOrderAndEncryptionIsNeverSwitchedOff() {
        // Arrange
        let encrypted = Self.edited(encrypted: true)

        // Act
        let none = RoomSettingsModel.changes(from: Self.current, to: Self.current)
        let several = RoomSettingsModel.changes(
            from: Self.current, to: Self.edited(name: "Ideas", topic: "", joinRule: .knock, history: .joined, encrypted: true))
        let offAgain = RoomSettingsModel.changes(from: encrypted, to: Self.current)

        // Assert
        #expect(none.isEmpty)
        #expect(several == [.name("Ideas"), .topic(""), .joinRule(.knock), .history(.joined), .enableEncryption])
        #expect(offAgain.isEmpty)
    }

    /// Letting guests in and keeping them out again are each one guest-access change saved without a confirmation;
    /// a room whose guests are unchanged sends nothing for them (`guest_access.md`).
    @Test(.timeLimit(.minutes(1))) func guestAccessToggleSavesOneGuestAccessChange() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = Self.model(gateways)
        let open = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .allowed)

        // Act
        model.save(open)
        let opened = await awaitState(of: model) { if case .saved = $0 { true } else { false } }
        let closing = RoomSettingsModel.changes(from: open, to: Self.current)
        let unchanged = RoomSettingsModel.changes(from: open, to: open)

        // Assert
        #expect(opened == .saved([RoomSettingResult(change: .guests(.allowed), outcome: .applied)]))
        #expect(closing == [.guests(.notAllowed)])
        #expect(unchanged.isEmpty)
    }

    /// Saving sends the changes one at a time and ends with one typed result per change.
    @Test(.timeLimit(.minutes(1))) func savingEndsWithOneTypedResultPerChange() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.setting = { change in
            if case .topic = change { .failed(.connection(.refused(.forbidden))) } else { .applied }
        }
        let gateways = ScriptedRoomGateways(script)
        let model = Self.model(gateways)

        // Act
        model.save(Self.edited(name: "Ideas", topic: "Daily"))
        let state = await awaitState(of: model) { if case .saved = $0 { true } else { false } }

        // Assert
        #expect(
            state
                == .saved([
                    RoomSettingResult(change: .name("Ideas"), outcome: .applied),
                    RoomSettingResult(change: .topic("Daily"), outcome: .failed(.connection(.refused(.forbidden)))),
                ]))
    }

    /// Switching encryption on asks first, declining changes nothing, and confirming sends the whole draft.
    @Test(.timeLimit(.minutes(1))) func encryptionAsksFirstAndDecliningChangesNothing() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = Self.model(gateways)
        let draft = Self.edited(name: "Ideas", encrypted: true)

        // Act
        model.save(draft)
        let asked = model.state
        model.declineEncryption()
        let declined = model.state
        model.save(draft)
        model.confirmEncryption()
        let saved = await awaitState(of: model) { if case .saved = $0 { true } else { false } }

        // Assert
        #expect(asked == .confirmingEncryption(draft))
        #expect(declined == .editing(Self.current))
        #expect(saved == .saved([RoomSettingResult(change: .name("Ideas"), outcome: .applied), RoomSettingResult(change: .enableEncryption, outcome: .applied)]))
        #expect(gateways.asked.count == 2)
    }

    /// A change that never answers is reported unfinished and the remaining changes still go out.
    @Test(.timeLimit(.minutes(1))) func silentChangeIsReportedUnfinishedAndTheRestStillGoOut() async {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.setting = { change in
            if case .name = change {
                await release.wait()
            }
            return .applied
        }
        let gateways = ScriptedRoomGateways(script)
        let model = Self.model(gateways, time: time)
        model.save(Self.edited(name: "Ideas", topic: "Daily"))
        await gateways.waitForCalls(1)
        await time.clock(of: .continuous).sleepers(atLeast: 1)

        // Act
        await time.advance(by: RoomSettingsModel.limit)
        let state = await awaitState(of: model) { if case .saved = $0 { true } else { false } }
        await release.open()

        // Assert
        #expect(
            state
                == .saved([
                    RoomSettingResult(change: .name("Ideas"), outcome: nil),
                    RoomSettingResult(change: .topic("Daily"), outcome: .applied),
                ]))
    }

    /// Settings the room changes to while editing replace the form; settings that arrive while saving wait.
    @Test(.timeLimit(.minutes(1))) func newerSettingsReplaceTheFormButNotARunningSave() async {
        // Arrange
        let release = Gate()
        var script = ScriptedRoomGateways.Script()
        script.setting = { _ in
            await release.wait()
            return .applied
        }
        let gateways = ScriptedRoomGateways(script)
        let model = Self.model(gateways)
        let newer = Self.edited(name: "Renamed elsewhere")

        // Act
        model.update(newer)
        let editing = model.state
        model.save(Self.edited(name: "Ideas"))
        await gateways.waitForCalls(1)
        model.update(Self.edited(name: "Again"))
        let saving = model.state
        await release.open()
        _ = await awaitState(of: model) { if case .saved = $0 { true } else { false } }
        model.dismiss()

        // Assert
        #expect(editing == .editing(newer))
        #expect(saving == .saving(done: [], remaining: 1))
        #expect(model.state == .editing(Self.edited(name: "Again")))
    }

    /// A report is sent with the trimmed reason and ends in `sent`, a typed failure or a timeout.
    @Test(.timeLimit(.minutes(1))) func reportIsSentWithTheTrimmedReasonAndEndsTyped() async throws {
        // Arrange
        let event = try EventId("$event:example.org")
        var script = ScriptedRoomGateways.Script()
        script.report = { _, reason in reason == "Spam" ? .sent : .failed(.connection(.offline)) }
        let gateways = ScriptedRoomGateways(script)
        let sent = ReportModel(target: .event(Self.room, event), reporter: gateways, time: ManualTimeSource().timeSource)
        let failed = ReportModel(target: .room(Self.room), reporter: gateways, time: ManualTimeSource().timeSource)

        // Act
        sent.send(reason: "  Spam \n")
        failed.send(reason: "Something else")
        let sentState = await awaitState(of: sent) { $0 == .sent }
        let failedState = await awaitState(of: failed) { $0 != .sending }

        // Assert
        #expect(sentState == .sent)
        #expect(failedState == .editing(nil, .connection(.offline)))
        #expect(Set(gateways.asked) == ["report Spam", "report Something else"])
    }

    /// A reason that is too long is named without a request, and an empty reason is allowed.
    @Test(.timeLimit(.minutes(1))) func tooLongReasonIsNamedAndEmptyReasonIsAllowed() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let long = ReportModel(target: .room(Self.room), reporter: gateways, time: ManualTimeSource().timeSource)
        let empty = ReportModel(target: .room(Self.room), reporter: gateways, time: ManualTimeSource().timeSource)

        // Act
        long.send(reason: String(repeating: "x", count: ReportModel.reasonLimit + 1))
        empty.send(reason: "")
        let sent = await awaitState(of: empty) { $0 == .sent }

        // Assert
        #expect(long.state == .editing(.reasonTooLong(limit: ReportModel.reasonLimit), nil))
        #expect(sent == .sent)
        #expect(gateways.asked == ["report "])
    }

    /// A report nobody answers ends as timed out and can be retried.
    @Test(.timeLimit(.minutes(1))) func silentReportTimesOutAndCanBeRetried() async {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.report = { _, _ in
            await release.wait()
            return .sent
        }
        let gateways = ScriptedRoomGateways(script)
        let model = ReportModel(target: .room(Self.room), reporter: gateways, time: time.timeSource)
        model.send(reason: "Spam")
        await gateways.waitForCalls(1)
        await time.clock(of: .continuous).sleepers(atLeast: 1)

        // Act
        await time.advance(by: ReportModel.limit)
        let timedOut = await awaitState(of: model) { $0 == .timedOut }
        await release.open()
        await yieldUntil { model.discardedResults >= 1 }
        let afterLate = model.state
        model.reset()

        // Assert
        #expect(timedOut == .timedOut)
        #expect(afterLate == .timedOut)
        #expect(model.state == .editing(nil, nil))
    }
}
