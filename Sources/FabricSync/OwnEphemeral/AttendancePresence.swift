package import FabricAPI
package import FabricCore
internal import FabricProtocol
package import FabricStore
internal import os
internal import Synchronization

/// Tells the server once when the person goes away from the Mac or comes back (DESIGN 3.24.2): one
/// `PUT /presence/{userId}/status` per change of `PresenceAttendance`, `unavailable` or `online`, with the status
/// message the server holds, so the change shows to others at once instead of after the long poll in flight.
///
/// The app's `/sync` requests carry the same judgement as `set_presence` (`RequestTiming.setPresence`), so a request
/// that fails is not tried again: the next poll says the same. Nothing is sent
/// - while the person does not show when they are online, or chose away themselves (`presence_outbox`): their choice
///   alone decides what others see, and attendance never sends for them;
/// - while nothing the server sent shows it keeps presence (no report of anyone online or away), as a server with
///   presence switched off sends none: such a server gets no presence request from attendance;
/// - after the server refused one, for the rest of the lease.
///
/// Only the app's owner of the account runs it, one per lease: the background part's `/sync` says `unavailable`
/// throughout and it sends no presence request of its own, so the two never both speak.
///
/// It also tells the attendance whether this account needs its timers (`PresenceAttendance.setDemand(_:for:)`): only
/// while a request could go out, that is the person shows when they are online, the server keeps presence and has not
/// refused; `refreshDemand()` reads that again after every commit of the account and every presence report, and the end
/// of the lease withdraws it.
///
/// ```swift
/// let publisher = AttendancePresence(attendance: attendance, user: me, account: key, sender: coordinator,
///                                    readers: readers, ephemeral: ephemeral)
/// group.addTask { await publisher.run() }
/// group.addTask { await publisher.followDemand(ephemeral.changes()) }
/// ```
package final class AttendancePresence: Sendable {
    /// What the person is doing.
    private let attendance: PresenceAttendance
    /// The account's user.
    private let user: UserId
    /// The account the requests are sent for.
    private let account: AccountKey
    /// The request coordinator.
    private let sender: any RequestSender
    /// The account's readers: the presence choice and status message.
    private let readers: ReaderPool
    /// The account's presence reports: whether the server keeps presence, and the status message it holds.
    private let ephemeral: any EphemeralReading
    /// Whether the server refused a request: none is sent again, and the timers are not asked for, for the lease.
    private let refused = Mutex(false)

    /// A publisher of `attendance` for `user`'s account `account`.
    package init(
        attendance: PresenceAttendance, user: UserId, account: AccountKey, sender: any RequestSender, readers: ReaderPool, ephemeral: any EphemeralReading
    ) {
        self.attendance = attendance
        self.user = user
        self.account = account
        self.sender = sender
        self.readers = readers
        self.ephemeral = ephemeral
    }

    /// Sends one request per change of the attendance after the call, until the task is cancelled or the server
    /// refused one.
    package func run() async {
        defer { attendance.setDemand(false, for: account) }
        await refreshDemand()
        var told = attendance.current
        while !Task.isCancelled {
            let generation = attendance.changes.generation
            let now = attendance.current
            guard now != told else {
                await attendance.changes.wait(since: generation)
                continue
            }
            told = now
            if case .refused = await publish(now) {
                return
            }
        }
    }

    /// Tells the attendance again whether this account needs its timers after each element of `changes`, until it ends
    /// or the task is cancelled.
    package func followDemand(_ changes: TrackedStream<Void>) async {
        for await _ in changes {
            await refreshDemand()
        }
    }

    /// Tells the attendance whether this account needs its timers now: the person shows when they are online, the server
    /// keeps presence and has not refused a request. A cancelled task (the lease ended) leaves it withdrawn.
    package func refreshDemand() async {
        let chosen = try? await readers.read { snapshot throws(StoreFailure) in try PresenceOutbox.chosen(in: snapshot) }.value
        let wanted = chosen == .online && Self.keepsPresence(ephemeral.snapshot().presence) && !refused.withLock { $0 }
        guard !Task.isCancelled else {
            return
        }
        attendance.setDemand(wanted, for: account)
    }

    /// Sends `attendance` once, unless the person's choice or the server rules it out.
    package func publish(_ attendance: Attendance) async -> AttendancePublication {
        let read = try? await readers.read { snapshot throws(StoreFailure) in
            (chosen: try PresenceOutbox.chosen(in: snapshot), status: try PresenceOutbox.statusMessage(in: snapshot))
        }
        guard let read else {
            return .notSent(.storeUnreadable)
        }
        guard case .online = read.value.chosen else {
            return .notSent(.choiceDecides)
        }
        let reports = ephemeral.snapshot().presence
        guard Self.keepsPresence(reports) else {
            return .notSent(.serverKeepsNone)
        }
        let status = reports[user].map { $0.statusMessage ?? "" } ?? read.value.status
        let presence: SetPresenceRequestPresence =
            switch attendance {
            case .present: .online
            case .away: .unavailable
            }
        do throws(NetworkFailure) {
            _ = try await sender.send(
                SetPresence(userId: user, request: SetPresenceRequest(presence: presence, statusMsg: status.isEmpty ? nil : status)),
                scope: .account(account), options: SendOptions(priority: .visible, trace: TraceID.random()))
            return .sent
        } catch .rejected {
            refused.withLock { $0 = true }
            self.attendance.setDemand(false, for: account)
            Log.sync.notice("the server refused the presence of the person's attendance; none is sent again for this lease")
            return .refused
        } catch {
            Log.sync.notice("the presence of the person's attendance was not sent: \(cases: error)")
            return .notSent(.failed)
        }
    }

    /// Whether `reports` show that the server keeps presence: someone, the account's user included, reported online or
    /// away. A server with presence switched off reports no one so (tuwunel sends no presence, Synapse none or offline).
    package static func keepsPresence(_ reports: [UserId: PresenceReport]) -> Bool {
        reports.values.contains { report in
            switch report.state.map(PresenceState.init(wireValue:)) {
            case .online?, .unavailable?: true
            case .offline?, .unknown?, nil: false
            }
        }
    }
}

/// How one publication of the attendance ended.
package enum AttendancePublication: Sendable, Equatable {
    /// The server took it.
    case sent
    /// The server refused it: none is sent again for the lease.
    case refused
    /// Nothing was sent, for this reason.
    case notSent(AttendanceSilence)
}

/// Why a change of the attendance sent nothing.
package enum AttendanceSilence: Sendable, Equatable {
    /// The person does not show when they are online, or chose away: their choice alone decides.
    case choiceDecides
    /// Nothing the server sent shows it keeps presence.
    case serverKeepsNone
    /// The store could not be read.
    case storeUnreadable
    /// The request failed; the next `/sync` says the same.
    case failed
}
