package import Foundation

/// The agent's side of the Mach service connection (agent access 3.2, 3.4) as an `NSXPCConnection` interface; the
/// bridge makes every call. The public XPC session API names no peer process, which the measurement needs, so the
/// connection is an `NSXPCConnection`, whose `processIdentifier` the listener reads when it accepts (CR-W12-48 as
/// built). Frames travel as `FrameCodec` bodies: the bridge delivers its frames one call each, and keeps one
/// `receive` call outstanding, which the agent answers with every frame queued for it, in order.
@objc package protocol AgentAccessAgentEnd {
    /// One `BridgeFrame` body.
    func deliver(_ frame: Data)
    /// Answers with the agent's next frames: one or more length-prefixed `AgentFrame` bodies, in order.
    func receive(reply: @escaping @Sendable (Data) -> Void)
    /// Answers once the connection passed both sides' requirements; the bridge's first call.
    func ping(reply: @escaping @Sendable () -> Void)
}

/// The interface of the agent's end.
package enum AgentAccessInterfaces {
    /// The agent end's interface.
    package static func agentEnd() -> NSXPCInterface {
        NSXPCInterface(with: (any AgentAccessAgentEnd).self)
    }
}
