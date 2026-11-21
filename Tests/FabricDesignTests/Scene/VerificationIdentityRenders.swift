import AppKit
import FabricCore
import FabricE2EE
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import SwiftUI
import Testing

@testable import FabricUI

/// Verification names the person or own device in the live C67 sheet.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VerificationIdentityRenders {
    /// Both kinds of peer are named in each appearance and retain the full identifying value after the title.
    @Test func namedVerificationShowsBothKindsOfPeer() throws {
        // Arrange
        DrawnTextReader.enable()
        let user = try UserId("@mira:example.org")
        let device = try DeviceId("TRAVEL7")
        let flow = VerificationFlowSnapshot(
            id: try FlowID("gallery-verification"), phase: .ready(ReadyInfo(ourMethods: [.sasV1], theirMethods: [.sasV1], shownCode: nil)))
        let subjects: [(state: String, subject: VerificationSubject, title: String, identifier: String)] = [
            ("person", VerificationSubject(peer: .person(user), name: "Mira"), "Verify Mira", user.rawValue),
            ("own-device", VerificationSubject(peer: .ownDevice(device), name: "Travel Laptop"), "Verify “Travel Laptop”", device.rawValue),
        ]
        let folder = try DesignRenders.folder(named: "verification-identity")

        // Act
        let renders = try subjects.flatMap { entry in
            let model = VerificationSheetModel(
                flow: flow, gateway: NoVerificationWrites(), languages: ["en"], time: ManualTimeSource().timeSource, subject: entry.subject)
            let view = VerificationSheetView(model: model, cameras: AbsentQRCodeCameras(), avatars: nil, resolve: nil, close: {})
            return try [RenderSet.a, .c].flatMap { set in
                try set.appearances.map { appearance in
                    let result = try SecurityRender.render(
                        view.environment(\.fabricContrast, set.contrast == .high ? .increased : .standard),
                        surface: "c-verification", state: entry.state, appearance: appearance, contrast: set.contrast, into: folder)
                    return (sidecar: result.sidecar, title: entry.title, identifier: entry.identifier)
                }
            }
        }

        // Assert
        #expect(renders.count == 8)
        #expect(renders.allSatisfy { sample in
            let headings = RenderedText.frames(of: sample.title, in: sample.sidecar)
            let ids = RenderedText.frames(of: sample.identifier, in: sample.sidecar)
            return sample.sidecar.render.size.width == 560 && !headings.isEmpty && !ids.isEmpty
                && (headings.map(\.y).min() ?? 0) < (ids.map(\.y).min() ?? 0)
        })
    }

    /// The waiting, negotiating and finishing pictures carry the actual progress arc in both appearances.
    @Test func verificationProgressRendersBesideItsStatus() throws {
        // Arrange
        DrawnTextReader.enable()
        let user = try UserId("@mira:example.org")
        let subject = VerificationSubject(peer: .person(user), name: "Mira")
        let flowID = try FlowID("gallery-verification")
        let finishing = PendingSignatures(subjects: VerifiedSubjects(user: user, device: nil, masterKey: nil), pending: [.peerMaster], next: .finish)
        let states: [(name: String, phase: VerificationPhase, sentence: String)] = [
            ("waiting", .requested(RequestInfo(ourMethods: [.sasV1], theirMethods: [], targets: [], origin: .sentByUs, buffered: [])),
                "Waiting for Mira to accept…"),
            ("negotiating", .sasNegotiating(.startHeld), "Preparing the comparison…"),
            ("finishing", .confirmingSignatures(finishing), "Finishing verification…"),
        ]
        let folder = try DesignRenders.folder(named: "verification-progress")

        // Act
        let renders = try states.flatMap { entry in
            let model = VerificationSheetModel(
                flow: VerificationFlowSnapshot(id: flowID, phase: entry.phase), gateway: NoVerificationWrites(), languages: ["en"],
                time: ManualTimeSource().timeSource, subject: subject)
            let view = VerificationSheetView(model: model, cameras: AbsentQRCodeCameras(), avatars: nil, resolve: nil, close: {})
            return try RenderSet.a.appearances.map { appearance in
                let output = try SecurityRender.render(
                    view, surface: "c-verification", state: entry.name, appearance: appearance, contrast: .standard, into: folder)
                return (sidecar: output.sidecar, sentence: entry.sentence)
            }
        }

        // Assert
        #expect(renders.count == 6)
        for sample in renders {
            let arcs = sample.sidecar.views.filter { $0.className.hasSuffix("SlackSpinnerView") && $0.visibility == .shown }
            let arc = try #require(arcs.first?.frame)
            let sentence = try #require(RenderedText.frames(of: sample.sentence, in: sample.sidecar).first)
            #expect(arcs.count == 1 && arc.width == 14 && arc.height == 14)
            #expect(arc.x + arc.width <= sentence.x)
        }
    }

    /// The rendering fixture never sends a verification action.
    nonisolated private struct NoVerificationWrites: VerificationActing {
        /// No command from an offscreen render is accepted.
        func submit(_ action: VerificationAction, to flow: FlowID) async -> VerificationSubmission {
            .failed(.internalFault)
        }
    }
}
