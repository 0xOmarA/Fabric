internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol

/// The request/ready framework: accepting, the fan-out answer, buffered in-room events and the QR code a ready
/// flow shows (EI 1.24, spec "Key verification framework").
extension VerificationMachine {
    /// A peer message while the flow is `requested`.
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
            let effects: [VerificationEffect] = others.isEmpty ? [] : [.send(accepted, to: .devices(others))]
            let readyInfo = ReadyInfo(
                ourMethods: request.ourMethods, theirMethods: ready.methods,
                shownCode: shownCode(ourMethods: request.ourMethods, theirMethods: ready.methods, peerDevice: device, context: context))
            return .moving(to: .ready(readyInfo), effects, fixing: FixedPeer(device: device, keys: nil))
        case (.responder, _):
            return unexpected(in: phase, context: context)
        }
    }

    /// The user accepts a requested flow: a received request is answered with `ready` (the methods both
    /// support); a legacy start is answered with `accept`.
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
            let common = request.ourMethods.filter { request.theirMethods.contains($0) }
            guard !common.isEmpty else {
                return .ignoring(phase, .notApplicable)
            }
            let ready = ReadyInfo(
                ourMethods: common, theirMethods: request.theirMethods,
                shownCode: shownCode(ourMethods: common, theirMethods: request.theirMethods, peerDevice: device, context: context))
            let body = VerificationBody.ready(VerificationReady(fromDevice: context.own.device, methods: common))
            return .moving(to: .ready(ready), [.send(body, to: .peer)])
        case .legacyStart(let start):
            return acceptStart(
                offer: start.offer, canonicalContent: start.canonicalContent, device: start.fromDevice, in: phase, context: context)
        case .sentByUs, .awaitingOwnRequest:
            return .ignoring(phase, .notApplicable)
        }
    }

    /// The QR code this device shows in a ready flow, when it advertised showing and the peer advertised
    /// scanning (both with `m.reciprocate.v1`), and the keys the mode needs are stored:
    ///
    /// - another user: mode 0x00 with our trusted master key and the peer's stored master key;
    /// - an own device, this device trusting the master key: mode 0x01 with the master key and the peer
    ///   device's key;
    /// - an own device, this device not trusting it yet: mode 0x02 with this device's key and the master key
    ///   as published.
    static func shownCode(
        ourMethods: [VerificationMethod], theirMethods: [VerificationMethod], peerDevice: DeviceId, context: VerificationContext
    ) -> VerificationQRCode? {
        guard ourMethods.contains(.qrCodeShowV1), ourMethods.contains(.reciprocateV1), theirMethods.contains(.qrCodeScanV1),
            theirMethods.contains(.reciprocateV1)
        else {
            return nil
        }
        let keys: (mode: QRVerificationMode, first: Ed25519PublicKey, second: Ed25519PublicKey)?
        if context.isOwnDeviceFlow {
            if let master = context.standing.trustedOwnMaster, let device = context.peer.devices[peerDevice] {
                keys = (.selfVerifyingTrustedMaster, master, device.deviceKey)
            } else if let master = context.standing.publishedOwnMaster {
                keys = (.selfVerifyingUntrustedMaster, context.own.deviceKey, master)
            } else {
                keys = nil
            }
        } else if let ours = context.standing.trustedOwnMaster, let theirs = context.peer.masterKey {
            keys = (.verifyingAnotherUser, ours, theirs)
        } else {
            keys = nil
        }
        guard let keys else {
            return nil
        }
        return try? VerificationQRCode(
            mode: keys.mode, flowId: context.flow.id.rawValue, firstKey: QRCodeKey(keys.first), secondKey: QRCodeKey(keys.second),
            sharedSecret: context.secrets.qrSecret)
    }
}
