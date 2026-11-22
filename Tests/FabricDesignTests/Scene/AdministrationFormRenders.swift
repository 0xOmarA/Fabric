import AppKit
import FabricComponents
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// The actual Server Administration sheet in a short host, with offered, pending and refused states.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AdministrationFormRenders {
    /// The state variants exercise limited permissions, a retained pending read and the distinct terminal warnings.
    @Test func administrationInAShortWindowShowsItsCurrentControlsAndReason() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "forms")
        let address = "2001:0db8:85a3:0000:0000:8a2e:0370:7334"
        let agent = "FabricClient/6.0 desktop session on macOS 26.1 (English, independent connection 456)"
        let retained = "Administrators of example.org can’t act on each other’s accounts."
        let inactive = "River doesn’t have an active account on example.org."
        let device = ServerAdministrationDevice(caption: "DEVICE-1", connections: (1...18).map { _ in
            ServerAdministrationConnection(address: address, lastSeen: "Last seen 2 hours ago", agent: agent)
        })
        let one = ServerAdministrationContent(person: "River", server: "example.org", suspend: .shown(isOn: false),
                                              lock: .absent, devices: [device], problem: nil)
        var pending = one
        pending.lock = .shown(isOn: true)
        pending.checkingAccess = true
        let administrator = ServerAdministrationContent(person: "River", server: "example.org", suspend: .absent,
                                                        lock: .absent, devices: nil, problem: retained)
        let missing = ServerAdministrationContent(person: "River", server: "example.org", suspend: .absent,
                                                  lock: .absent, devices: nil, problem: inactive)
        let states = [("offered", one, 1, 1), ("pending", pending, 2, 0), ("administrator", administrator, 0, 0), ("inactive", missing, 0, 0)]
        var samples: [Sample] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for (state, content, count, live) in states {
                let controller = ServerAdministrationSheet(content: content, parentHeight: 480)
                let window = SheetWindow(contentViewController: controller)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                _ = controller.view
                let sheet = try #require(controller.sheet)
                let size = sheet.fittingSize
                window.setContentSize(size)
                let key = try RenderKey(surface: "c-administration", state: state, appearance: appearance, contrast: .standard,
                                        size: DesignSize(width: Int(size.width.rounded()), height: Int(size.height.rounded())))
                let render = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                let mounted = Self.views(under: sheet)
                let switches = mounted.compactMap { $0 as? DetailsCheckbox }
                let viewport = mounted.compactMap { $0 as? AppKitFormViewport }.first
                let words = RenderedText.texts(in: render.sidecar) + render.sidecar.views.compactMap { $0.accessibility?.label }
                samples.append(Sample(words: words, count: switches.count, enabled: switches.filter(\.isEnabled).count,
                                      nextCount: count, nextEnabled: live, reason: content.problem,
                                      viewport: viewport?.visibleHeight, height: size.height))
            }
        }

        // Assert
        #expect(samples.count == 8)
        for sample in samples {
            #expect(sample.count == sample.nextCount && sample.enabled == sample.nextEnabled)
            #expect(RenderedText.contains(L10n.serverAdminTitle(), in: sample.words))
            #expect(RenderedText.contains(L10n.serverAdminDone(), in: sample.words))
            #expect(sample.height <= 384)
            if let reason = sample.reason {
                #expect(RenderedText.contains(reason, in: sample.words))
                #expect(sample.viewport == nil)
            } else {
                #expect((sample.viewport ?? 0) > 0)
            }
        }
    }

    /// A snapshot of the rendered sheet and the controls it exposes.
    private struct Sample {
        /// Native and accessibility strings after layout.
        let words: [String]
        /// Mounted switches.
        let count: Int
        /// Switches that can be pressed.
        let enabled: Int
        /// The state's expected switch count.
        let nextCount: Int
        /// The state's expected actionable count.
        let nextEnabled: Int
        /// The state's explanation, if it refuses access.
        let reason: String?
        /// Measured visible viewport height when session rows are available.
        let viewport: CGFloat?
        /// Fitted height including the chrome.
        let height: CGFloat
    }

    /// Reads the mounted native sheet tree.
    private static func views(under parent: NSView) -> [NSView] {
        [parent] + parent.subviews.flatMap { views(under: $0) }
    }
}
