/// What must happen right before a request's first byte may be written, set by whoever owns the request's effect
/// (backbone 4.4, attack R2-INTEGRITY-09).
///
/// The work engine runs a step whose request bytes are frozen with a gate that records, in the account store, that a
/// request of the step is about to leave this Mac (`IntentTransmission`); FabricNet passes every request it is about
/// to start through the gate, after admission, credentials and the request's slot and just before the transport starts
/// it, so a request held at admission (offline, paused, behind a breaker) or waiting for a slot, or cancelled there,
/// never counts as having left. A gate that answers `false`
/// (the step's row changed or left the store meanwhile, as a cancel removes it) stops the request before it starts.
///
/// ```swift
/// let result = await RequestStartGate.$current.withValue({ await arm() }) { await send() }
/// ```
package enum RequestStartGate {
    /// The gate of the current task's requests, `nil` for requests no step owns.
    @TaskLocal package static var current: (@Sendable () async -> Bool)?
}
