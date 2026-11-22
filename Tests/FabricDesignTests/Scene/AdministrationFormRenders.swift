import AppKit
import FabricComponents
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// The actual short-host Server Administration sheet at both of its supported widths.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AdministrationFormRenders {
    /// The complete address and agent survive native truncation in every appearance and measure.
    private static let address = "2001:0db8:85a3:0000:0000:8a2e:0370:7334"
    /// The copy can distinguish sessions that share the same client prefix.
    private static let agent = "FabricClient/6.0 desktop session on macOS 26.1 (English, independent connection 456)"

    /// Captures empty, mixed, loaded, pending, offline and refused states of the production sheet.
    @Test func administrationStatesAtBothWidths() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "forms")
        let fixtures = Self.fixtures()
        let widths: [CGFloat] = [320, 480]
        var samples: [Sample] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for width in widths {
                for fixture in fixtures {
                    let controller = ServerAdministrationSheet(content: fixture.content, parentHeight: 480, parentWidth: width)
                    let window = SheetWindow(contentViewController: controller)
                    window.styleMask = [.titled, .fullSizeContentView]
                    window.titleVisibility = .hidden
                    window.titlebarAppearsTransparent = true
                    window.isReleasedWhenClosed = false
                    defer { window.close() }
                    _ = controller.view
                    let sheet = try #require(controller.sheet)
                    let size = sheet.fittingSize
                    window.setContentSize(size)
                    let frame = window.frame.size
                    let key = try RenderKey(surface: "c-administration", state: fixture.state, appearance: appearance, contrast: .standard,
                                            size: DesignSize(width: Int(frame.width.rounded()), height: Int(frame.height.rounded())))
                    let render = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                    let mounted = Self.views(under: sheet)
                    let switches = mounted.compactMap { $0 as? FormToggle }
                    let viewport = mounted.compactMap { $0 as? AppKitFormViewport }.first
                    let connection = mounted.compactMap { $0 as? AppKitFormMetadataView }.first
                    let words = RenderedText.texts(in: render.sidecar) + render.sidecar.views.compactMap { $0.accessibility?.label }
                    samples.append(Sample(fixture: fixture, words: words, width: width, size: size, switches: switches.count,
                                          enabled: switches.filter(\.isEnabled).count, skeletons: mounted.filter { $0 is SkeletonPlaceholderView }.count,
                                          viewport: viewport?.visibleHeight, fullAddress: connection?.heading.toolTip, fullAgent: connection?.detail?.toolTip,
                                          wholeBody: controller.scrollsWholeBody))
                }
            }
        }

        // Assert
        #expect(samples.count == fixtures.count * 4)
        for sample in samples {
            #expect(sample.size.width == sample.width && sample.size.height <= 384, "\(sample.fixture.state) at \(sample.width): \(sample.size)")
            #expect(sample.switches == sample.fixture.switches)
            #expect(sample.enabled == sample.fixture.enabled)
            #expect(sample.skeletons == sample.fixture.skeletons)
            #expect(RenderedText.contains(L10n.serverAdminTitle(), in: sample.words))
            #expect(RenderedText.contains(L10n.serverAdminDone(), in: sample.words))
            if let line = sample.fixture.line {
                #expect(RenderedText.contains(line, in: sample.words), "Missing line in \(sample.fixture.state)")
            }
            if sample.fixture.content.devices?.isEmpty == false {
                #expect((sample.viewport ?? 0) > 0, "\(sample.fixture.state) at \(sample.width): \(String(describing: sample.viewport))")
                #expect(sample.fullAddress == Self.address && sample.fullAgent == Self.agent)
            } else {
                // Without sessions a viewport shows only when the whole body scrolls in a narrow or short parent.
                #expect(sample.viewport == nil || (sample.wholeBody && (sample.viewport ?? 0) > 0), "\(sample.fixture.state) at \(sample.width)")
            }
        }
    }

    /// Builds all independently rendered states from production sheet data.
    private static func fixtures() -> [Fixture] {
        let connection = ServerAdministrationConnection(address: address, lastSeen: "Last seen 2 hours ago", agent: agent)
        let device = ServerAdministrationDevice(caption: "DEVICE-1", connections: [connection])
        let longDevice = ServerAdministrationDevice(caption: device.caption, connections: Array(repeating: connection, count: 18))
        let empty = ServerAdministrationContent(person: "River", server: "example.org", suspend: .absent, lock: .absent, devices: [], problem: nil)
        var one = empty
        one.suspend = .shown(isOn: false)
        one.devices = [longDevice]
        var mixed = one
        mixed.lock = .reading
        mixed.readingActions = [.lock]
        mixed.devices = [device]
        var pending = empty
        pending.suspend = .reading
        pending.lock = .reading
        pending.readingActions = [.suspend, .lock]
        pending.readingSessions = true
        var completed = mixed
        completed.lock = .shown(isOn: true)
        completed.readingActions = []
        var offline = completed
        offline.offline = true
        var writing = completed
        writing.pendingActions = [.lock]
        let administrator = L10n.serverAdminOtherAdministrator(name: UserText(empty.person), server: empty.server)
        let inactive = L10n.serverAdminInactiveSubject(name: UserText(empty.person), server: empty.server)
        let revoked = L10n.serverAdminLostAccess(server: empty.server)
        let unavailable = L10n.serverAdminReadFailed(name: UserText(empty.person))
        var retry = empty
        retry.problem = unavailable
        retry.retryRead = true
        return [
            Fixture("empty", empty),
            Fixture("offered", one, switches: 1, enabled: 1),
            Fixture("mixed", mixed, switches: 1, enabled: 1, skeletons: 1),
            Fixture("pending", pending, skeletons: 2, line: L10n.serverAdminSessions()),
            Fixture("loaded", completed, switches: 2, enabled: 2),
            Fixture("offline", offline, switches: 2, line: L10n.serverAdminOffline()),
            Fixture("writing", writing, switches: 2, enabled: 1, line: L10n.serverAdminUpdatingLock()),
            Fixture("administrator", Self.refused(empty, with: administrator), line: administrator),
            Fixture("inactive", Self.refused(empty, with: inactive), line: inactive),
            Fixture("lost-grant", Self.refused(empty, with: revoked), line: revoked),
            Fixture("retry", retry, line: FormsCopy.tryAgain),
        ]
    }

    /// A terminal state explains the reason without offering unrelated controls.
    private static func refused(_ base: ServerAdministrationContent, with reason: String) -> ServerAdministrationContent {
        var content = base
        content.problem = reason
        return content
    }

    /// The production content and what the fixture should expose.
    private struct Fixture {
        /// The artifact's state name.
        let state: String
        /// The production sheet data.
        let content: ServerAdministrationContent
        /// The number of mounted switches.
        let switches: Int
        /// The number of actionable switches.
        let enabled: Int
        /// The number of unknown switch values shown as skeletons.
        let skeletons: Int
        /// The state's additional visible line or action.
        let line: String?

        /// Declares the expected state of the production controls.
        init(_ state: String, _ content: ServerAdministrationContent, switches: Int = 0, enabled: Int = 0, skeletons: Int = 0, line: String? = nil) {
            self.state = state
            self.content = content
            self.switches = switches
            self.enabled = enabled
            self.skeletons = skeletons
            self.line = line
        }
    }

    /// A sampled render with its real native controls and layout.
    private struct Sample {
        /// The state this sample displayed.
        let fixture: Fixture
        /// Native or accessibility strings after layout.
        let words: [String]
        /// Requested width.
        let width: CGFloat
        /// Actual fitted size.
        let size: CGSize
        /// Mounted switches.
        let switches: Int
        /// Switches that can be pressed.
        let enabled: Int
        /// Unknown values shown as skeletons.
        let skeletons: Int
        /// Visible height of the scrolling area, if used.
        let viewport: CGFloat?
        /// The unchanged address and user agent exposed by the native labels.
        let fullAddress: String?
        /// The complete client description on its tooltip.
        let fullAgent: String?
        /// Whether the sheet scrolls everything above its trailing lines, as a narrow or short parent needs.
        let wholeBody: Bool
    }

    /// Reads the mounted native sheet tree.
    private static func views(under parent: NSView) -> [NSView] {
        [parent] + parent.subviews.flatMap { views(under: $0) }
    }
}
