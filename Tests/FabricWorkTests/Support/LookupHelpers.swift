import FabricStore
import FabricWork

extension IntentInsertion {
    /// Whether a new row was written.
    var isInserted: Bool {
        guard case .inserted = self else {
            return false
        }
        return true
    }
}

extension IntentLookup<IntentHeader> {
    /// The state of a found row; tests compare it after `eventually` showed the row exists.
    var state: IntentState? {
        guard case .found(let header) = self else {
            return nil
        }
        return header.state
    }

    /// The step of a found row.
    var step: String? {
        guard case .found(let header) = self else {
            return nil
        }
        return header.step
    }

    /// The park reason of a found row.
    var parkReason: ReasonColumn<ParkReason>? {
        guard case .found(let header) = self else {
            return nil
        }
        return header.parkReason
    }

    /// The terminal reason of a found row.
    var terminalReason: ReasonColumn<TerminalReason>? {
        guard case .found(let header) = self else {
            return nil
        }
        return header.terminalReason
    }

    /// The attempt count of a found row.
    var attempts: Int64? {
        guard case .found(let header) = self else {
            return nil
        }
        return header.attempts
    }

    /// The lane of a found row.
    var lane: StoredLane? {
        guard case .found(let header) = self else {
            return nil
        }
        return header.lane
    }

    /// The payload version of a found row.
    var payloadVersion: Int64? {
        guard case .found(let header) = self else {
            return nil
        }
        return header.payloadVersion.value
    }
}

extension StoredLane {
    /// The lane position of a serial row, 0 for an independent one.
    var position: Int64 {
        switch self {
        case .independent: 0
        case .serial(_, let position): position
        }
    }
}
