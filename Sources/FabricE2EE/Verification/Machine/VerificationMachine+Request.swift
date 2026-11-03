internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol

/// The request/ready framework: accepting, the fan-out answer, buffered in-room events and the QR code a ready
/// flow shows (EI 1.24, spec "Key verification framework").
extension VerificationMachine {
    /// A peer message while the flow is `requested`. A `ready` from a device the store does not list marks the peer's
    /// list due, as a received request does: an in-room request reaches every device of the peer, so one added since the
    /// last answer can take it, and the user's start or scan, or the peer's start or reciprocate, then waits for the
    /// query that lists it (`awaitsKeys`) instead of failing the flow as for an unknown device.
    static func receiveRequested(_ message: PeerMessage, request: RequestInfo, context: VerificationContext)
        -> VerificationTransition
    {
        let phase = VerificationPhase.requested(request)
        switch (context.flow.role, request.origin) {
        case (_, .awaitingOwnRequest):
            return VerificationTransition(
                phase: .requested(
                    RequestInfo(
                        ourMethods: request.ourMethods, theirMethods: request.theirMethods, targets: request.targets,
                        origin: request.origin, buffered: request.buffered + [message])),
                effects: [], fixedPeer: nil, disposition: .applied, progress: .unchanged)
        case (.initiator, _):
            guard case .ready(let ready) = message.body else {
                return unexpected(in: phase, context: context)
            }
            let device = ready.fromDevice
            guard request.targets.isEmpty || request.targets.contains(device) else {
                return .ignoring(phase, .foreignSender)
            }
            let others = request.targets.filter { $0 != device }
            let accepted = VerificationBody.cancel(VerificationCancel(code: .accepted, reason: "Accepted on another device"))
            var effects: [VerificationEffect] = others.isEmpty ? [] : [.send(accepted, to: .devices(others))]
            if context.peer.devices[device] == nil {
                effects.append(.refreshDeviceLists([context.flow.peerUser]))
            }
            let readyInfo = ReadyInfo(
                ourMethods: request.ourMethods, theirMethods: ready.methods,
                shownCode: shownCode(ourMethods: request.ourMethods, theirMethods: ready.methods, peerDevice: device, context: context))
            return .moving(to: .ready(readyInfo), effects, fixing: FixedPeer(device: device, keys: nil))
        case (.responder, _):
            return unexpected(in: phase, context: context)
        }
    }

    /// The user accepts a requested flow: a received request is answered with `ready` advertising
    /// `RequestInfo.readyMethods`; a legacy start is answered with `accept`, at once or once the starting device's keys
    /// are listed (`acceptOrHold`). A request that shares no method (`sharesAMethod`) is not answered: the user can only
    /// decline it.
    static func accept(_ request: RequestInfo, context: VerificationContext) -> VerificationTransition {
        let phase = VerificationPhase.requested(request)
        guard context.flow.role == .responder else {
            return .ignoring(phase, .notApplicable)
        }
        switch request.origin {
        case .received:
            guard let device = context.flow.peerDevice else {
                return .ignoring(phase, .notApplicable)
            }
            guard request.sharesAMethod else {
                return .ignoring(phase, .notApplicable)
            }
            let methods = request.readyMethods
            let ready = ReadyInfo(
                ourMethods: methods, theirMethods: request.theirMethods,
                shownCode: shownCode(ourMethods: methods, theirMethods: request.theirMethods, peerDevice: device, context: context))
            let body = VerificationBody.ready(VerificationReady(fromDevice: context.own.device, methods: methods))
            return .moving(to: .ready(ready), [.send(body, to: .peer)])
        case .legacyStart(let start):
            return acceptOrHold(start, in: phase, context: context)
        case .sentByUs, .awaitingOwnRequest:
            return .ignoring(phase, .notApplicable)
        }
    }

    /// The QR code this device shows in a ready flow, when it advertised showing and the peer advertised
    /// scanning (both with `m.reciprocate.v1`), and the keys the mode needs are stored:
    ///
    /// - another user: mode 0x00 with our trusted master key and the peer's stored master key;
    /// - an own device, this device trusting the master key: mode 0x01 with the master key and the peer
    ///   device's key as listed, and no code while the peer device is not listed (mode 0x02 says this device does
    ///   not trust the master key, so the new device's scan of it would fail);
    /// - an own device, this device not trusting it yet: mode 0x02 with this device's key and the master key
    ///   as published.
    ///
    /// A key missing now may come with a due `/keys/query` of the peer's list: the code is then built when that query
    /// is answered (`deviceListAnswered`), never from the keys stored before it.
    static func shownCode(
        ourMethods: [VerificationMethod], theirMethods: [VerificationMethod], peerDevice: DeviceId, context: VerificationContext
    ) -> VerificationQRCode? {
        guard ourMethods.contains(.qrCodeShowV1), ourMethods.contains(.reciprocateV1), theirMethods.contains(.qrCodeScanV1),
            theirMethods.contains(.reciprocateV1)
        else {
            return nil
        }
        guard let keys = shownKeys(peerDevice: peerDevice, context: context) else {
            return nil
        }
        return try? VerificationQRCode(
            mode: keys.mode, flowId: context.flow.id.rawValue, firstKey: QRCodeKey(keys.first), secondKey: QRCodeKey(keys.second),
            sharedSecret: context.secrets.qrSecret)
    }

    /// A query of the peer user's list was answered while the flow is `ready` without a code to show: the code is built
    /// now if the answer brought the keys its mode needs. The deadline stays, since nothing was exchanged.
    static func showingAnsweredCode(_ ready: ReadyInfo, context: VerificationContext) -> VerificationTransition {
        let phase = VerificationPhase.ready(ready)
        guard ready.shownCode == nil, let device = context.flow.peerDevice,
            let code = shownCode(ourMethods: ready.ourMethods, theirMethods: ready.theirMethods, peerDevice: device, context: context)
        else {
            return .ignoring(phase, .notApplicable)
        }
        return VerificationTransition(
            phase: .ready(ReadyInfo(ourMethods: ready.ourMethods, theirMethods: ready.theirMethods, shownCode: code)), effects: [], fixedPeer: nil,
            disposition: .applied, progress: .unchanged)
    }

    /// The mode and keys of the code this device shows, when the keys the mode needs are stored.
    private static func shownKeys(peerDevice: DeviceId, context: VerificationContext) -> ShownKeys? {
        if context.isOwnDeviceFlow {
            if let master = context.standing.trustedOwnMaster {
                return context.peer.devices[peerDevice].map { ShownKeys(mode: .selfVerifyingTrustedMaster, first: master, second: $0.deviceKey) }
            }
            return context.standing.publishedOwnMaster.map {
                ShownKeys(mode: .selfVerifyingUntrustedMaster, first: context.own.deviceKey, second: $0)
            }
        }
        guard let ours = context.standing.trustedOwnMaster, let theirs = context.peer.masterKey else {
            return nil
        }
        return ShownKeys(mode: .verifyingAnotherUser, first: ours, second: theirs)
    }
}

/// The keys a shown QR code carries for its mode.
private struct ShownKeys {
    /// The mode.
    let mode: QRVerificationMode
    /// The displaying side's own key.
    let first: Ed25519PublicKey
    /// The key the displaying side believes the other side has.
    let second: Ed25519PublicKey
}
