package import FabricCore
package import FabricNotify
internal import FabricRuntime
internal import os

/// The notice an agent that stops for an update leaves behind (PN 1.4, `restartOnUpdate`): "Fabric was updated. Open
/// Fabric once to keep notifications working when it is closed."
///
/// The agent exits so launchd starts the build on disk. When that build's agent starts, it withdraws the notice; when
/// it does not (launchd refused the new executable, or the bundle went elsewhere), nothing runs to say so, so the
/// stopping agent hands the notice to the notification center itself, to show `delay` later unless an agent of the new
/// build withdraws it first. Nothing notifies while the app runs: the app re-registers the background item and its
/// window says what happens (PN 1.2.3).
///
/// ```swift
/// await notice.withdraw()      // an agent started
/// await notice.schedule()      // it stops for an update
/// ```
package protocol UpdateNoticing: Sendable {
    /// The agent is about to exit for an update, while it delivered: the notice is shown `delay` from now unless an agent
    /// withdraws it first.
    func schedule() async
    /// An agent started: a notice an earlier agent left, shown or still waiting, is withdrawn.
    func withdraw() async
}

/// The update notice through the bundle's notification center: the agent-scope health notice (`fab1.h.agent`), which
/// no health pass wants, so a shown one also goes at the next agent's first health pass.
package struct PresenterUpdateNotice: UpdateNoticing {
    /// PN 1.4's wait for an agent of the disk build: launchd's 10 s throttle between launches (F-PN28) and a start that
    /// is merely slow.
    package static let delay: Duration = .seconds(20)

    /// The bundle's presenter.
    private let presenter: any NotificationPresenter
    /// Renders the notice's text.
    private let renderer: NotificationTextRenderer
    /// The data root, whose `app.lock` says whether the app runs.
    private let paths: FabricPaths

    /// The notice through `presenter`, rendered by `renderer`, left out while the app of `paths` runs.
    package init(presenter: any NotificationPresenter, renderer: NotificationTextRenderer, paths: FabricPaths) {
        self.presenter = presenter
        self.renderer = renderer
        self.paths = paths
    }

    /// The notice, shown `delay` from now, unless the app runs.
    package func schedule() async {
        guard case .notRunning = RoleLock.isAppRunning(paths) else {
            Log.notifications.notice("update notice: the app runs, so its window says what happens; no notice")
            return
        }
        do {
            let notice = HealthNotice(scope: .agent, problem: try HealthProblemCode("agentOutdated"), text: .agentUpdated)
            try await presenter.add(try notice.request(renderer: renderer, alerting: .alert, timing: .after(Self.delay)))
            Log.notifications.notice("update notice: shown in 20 s unless an agent of the new build withdraws it")
        } catch {
            Log.notifications.error("update notice: it could not be handed to the notification center: \(cases: error)")
        }
    }

    /// Withdraws the agent-scope notice, shown or waiting.
    package func withdraw() async {
        do {
            await presenter.remove([try NotificationIdentifier.health(.agent)])
        } catch {
            Log.notifications.fault("update notice: its identifier is malformed: \(cases: error)")
        }
    }
}
