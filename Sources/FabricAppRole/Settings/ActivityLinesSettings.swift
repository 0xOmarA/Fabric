internal import FabricAccount
internal import FabricCore
package import FabricPresentation
internal import FabricStore
internal import FabricSync
package import FabricUI
internal import os

/// Settings' activity section of one account (DESIGN 3.8.8.4): reads the account's choices, and reads them again at
/// every change of its account data, so a choice made on another Mac shows when it arrives; records each change as one
/// edit and follows it until the server took or refused it.
///
/// A checkbox shows its new value at once and keeps it: the change is held here (`Proposal`) until sync stores the
/// account's document in a commit after the change was recorded, which is the server's answer to it (or a later choice
/// from another Mac, which then shows), offline too, since the edit waits and is sent when the server can be reached.
/// The store's pending echo of the edit shows the same value meanwhile; holding the change here also covers the moment
/// between the server's acceptance, which removes that echo, and sync's copy. A change the server refused, or that could
/// not be recorded, is dropped: the checkbox goes back to what the store holds, never showing a choice the server did not
/// take, and the line under it says so with Try Again. A guest's account has no account data, so a guest gets the guest
/// line.
@MainActor
package final class ActivityLinesSettingsPane {
    /// The section's model.
    package let model: ActivityLinesSettingsModel
    /// The account's session.
    private let session: AccountSession
    /// The section's background work.
    private let tasks: ModelTasks
    /// The changes made here that sync has not answered yet, by kind.
    private var proposed: [ActivityLineKind: Proposal] = [:]
    /// The kind whose last change the server refused, with the choice Try Again makes again.
    private var refused: (kind: ActivityLineKind, setting: ActivityLineSetting)?
    /// The account's choices as last read.
    private var stored: ActivityLineSettings?
    /// The number of the latest read, so an earlier read that ends later is dropped.
    private var reads = 0
    /// The number of the latest change, so a proposal names the change it is of.
    private var changes = 0

    /// The section of `session`'s account, working on `tasks`.
    package init(session: AccountSession, tasks: ModelTasks) {
        self.session = session
        self.tasks = tasks
        let relay = ActivityLinesActionRelay()
        model = ActivityLinesSettingsModel(facts: .reading) { relay.forward($0) }
        relay.target = { [weak self] action in self?.perform(action) }
        follow()
    }

    /// Carries out what the section asked for.
    private func perform(_ action: ActivityLinesSettingsAction) {
        switch action {
        case .set(let kind, let setting): change(kind, to: setting)
        case .retry(let kind):
            if let refused, refused.kind == kind {
                change(kind, to: refused.setting)
            }
        }
    }

    /// Shows `kind` as `setting` at once and records the change.
    private func change(_ kind: ActivityLineKind, to setting: ActivityLineSetting) {
        if refused?.kind == kind {
            refused = nil
        }
        changes += 1
        let number = changes
        proposed[kind] = Proposal(setting: setting, number: number, recordedAfter: nil)
        show()
        let backend = session.surface.activityLines
        let capabilities = session.capabilities.current
        tasks.spawn { [weak self] in
            let bound = try? await backend.commitNow()
            self?.recorded(kind, number: number, after: bound)
            let write = await backend.set(kind, to: setting, capabilities: capabilities)
            let end: CommandEnd
            switch write {
            case .queued(let change): end = await backend.follow(change)
            case .unchanged: end = .accepted
            case .refused, .failed: end = .failed(.storage)
            }
            self?.ended(kind, number: number, end)
        }
    }

    /// The change `number` of `kind` is recorded after the commit `bound`: sync's copy stored by a later commit answers it.
    private func recorded(_ kind: ActivityLineKind, number: Int, after bound: Int64?) {
        guard let proposal = proposed[kind], proposal.number == number else {
            return
        }
        proposed[kind] = Proposal(setting: proposal.setting, number: number, recordedAfter: bound ?? Int64.max)
    }

    /// The change `number` of `kind` ended as `end`: a refusal drops it and says so (a refused activity line edit leaves
    /// its document's lane and reads as withdrawn, nothing here cancels one); otherwise sync's copy answers it.
    private func ended(_ kind: ActivityLineKind, number: Int, _ end: CommandEnd) {
        switch end {
        case .accepted, .stoppedWaiting:
            return
        case .failed, .withdrawn:
            guard let proposal = proposed[kind], proposal.number == number else {
                return
            }
            proposed[kind] = nil
            refused = (kind, proposal.setting)
            show()
            tasks.spawn { [weak self] in await self?.read() }
        }
    }

    /// Reads the choices now and again at every change of the account's data.
    private func follow() {
        let subscription = session.surface.feed.subscribe([.accountData])
        tasks.spawn { [weak self] in
            await self?.read()
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.read()
            }
        }
    }

    /// Reads the account's choices; a change sync's copy answered is no longer held.
    private func read() async {
        reads += 1
        let number = reads
        let read: (settings: ActivityLineSettings, stored: Int64?)
        do throws(StoreFailure) {
            read = try await session.surface.activityLines.settingsWithStoredCommit()
        } catch {
            Log.ui.error("the activity line settings could not be read: \(cases: error)")
            return
        }
        guard number == reads else {
            return
        }
        stored = read.settings
        if let storedCommit = read.stored {
            proposed = proposed.filter { _, proposal in
                guard let bound = proposal.recordedAfter else {
                    return true
                }
                return storedCommit <= bound
            }
        }
        show()
    }

    /// Shows the stored choices with the changes held here.
    private func show() {
        guard session.capabilities.current.availability(of: .chooseActivityLines) == .offered else {
            model.show(.guest)
            return
        }
        guard let stored else {
            model.show(.reading)
            return
        }
        var hidden = stored.hidden
        for (kind, proposal) in proposed {
            switch proposal.setting {
            case .show: hidden.remove(kind)
            case .hide: hidden.insert(kind)
            }
        }
        model.show(.rows(ActivityLineSettings(hidden: hidden, origin: stored.origin), refused: refused?.kind))
    }
}

/// A change made in the section that sync has not answered yet.
private struct Proposal {
    /// The choice.
    let setting: ActivityLineSetting
    /// The change's number.
    let number: Int
    /// The store's commit before the change was recorded; nil until it is known.
    let recordedAfter: Int64?
}

/// Hands the section's actions to its pane, which exists only once the model it builds is made.
@MainActor
private final class ActivityLinesActionRelay {
    /// The pane's handler.
    var target: ((ActivityLinesSettingsAction) -> Void)?

    /// Hands `action` on.
    func forward(_ action: ActivityLinesSettingsAction) {
        target?(action)
    }
}
