internal import FabricCore
internal import Foundation
internal import os

/// `SIGTERM` as a stop request (backbone 3.3, PN 1.2.4): a `DispatchSource` signal source on a dedicated queue, its
/// handler inside an `autoreleasepool` as every callback of the headless role must (backbone 6.4). The handler only
/// feeds the tracked event feed (`AgentEventFeed.requestStop`): the lifecycle hears `terminate` and the stop bound
/// (`StopBound`) starts counting on the role's clock; no task waits on the source itself.
package final class TerminationSignal: Sendable {
    /// The signal source, kept for the life of the process.
    private let source: any DispatchSourceSignal

    /// Installs the source: `SIGTERM`'s default action is replaced by `feed.requestStop(.sigterm)`.
    package init(feed: AgentEventFeed) {
        let queue = DispatchQueue(label: "app.fabric.agent.signals")
        signal(SIGTERM, SIG_IGN)
        source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        source.setEventHandler {
            autoreleasepool {
                Log.launch.notice("SIGTERM received; the agent stops")
                feed.requestStop(.sigterm)
            }
        }
        source.resume()
    }
}
