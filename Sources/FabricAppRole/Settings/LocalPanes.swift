internal import FabricPresentation
package import AppKit
internal import FabricCore
package import FabricMedia
package import FabricTextLayout
package import FabricUI
internal import FabricVoIP
package import FabricCallMedia
internal import os

/// Settings › Appearance (ES 1.8.11, 1.8.10 DESKTOP-08): the timeline's text size, the same setting View › Bigger,
/// Smaller and Actual Size change, offered as one pop-up of the commands' steps. The colours follow the system
/// appearance, so the pane offers no theme of its own.
package final class AppearancePaneController: NSViewController {
    /// The size pop-up.
    package let sizes = NSPopUpButton(frame: .zero, pullsDown: false)
    /// The size shown when the pane opened.
    private let current: TextSize
    /// Applies a chosen size to the window.
    private let apply: (TextSize) -> Void

    /// A pane showing `current`, applying a choice through `apply`.
    package init(current: TextSize, apply: @escaping (TextSize) -> Void) {
        self.current = current
        self.apply = apply
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The label and the pop-up of sizes.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
        let label = NSTextField(labelWithString: AppCopy.textSizeLabel)
        label.frame = NSRect(x: 24, y: 140, width: 160, height: 22)
        for points in TextSizeSteps.points {
            sizes.addItem(withTitle: AppCopy.points(points))
        }
        sizes.selectItem(at: TextSizeSteps.points.firstIndex { $0 >= current.points } ?? 0)
        sizes.target = self
        sizes.action = #selector(chooseSize(_:))
        sizes.setAccessibilityLabel(AppCopy.textSizeLabel)
        sizes.frame = NSRect(x: 190, y: 136, width: 140, height: 28)
        container.addSubview(label)
        container.addSubview(sizes)
        view = container
    }

    /// The user chose a size.
    @objc package func chooseSize(_ sender: Any?) {
        let index = sizes.indexOfSelectedItem
        guard TextSizeSteps.points.indices.contains(index), let size = try? TextSize(points: TextSizeSteps.points[index]) else {
            return
        }
        apply(size)
    }
}

/// Settings › Media (ES 1.8.11, 1.5.3, 1.5.6): how much the media cache of each opened account holds, Clear Media Cache,
/// which asks first (only the confirmation constructs the consent the cache's deletion takes, backbone 5.4), and the
/// automatic download limit of encrypted images and gallery pictures.
package final class MediaPaneController: NSViewController {
    /// The caches of the accounts the window opened.
    private let caches: [DiskMediaCache]
    /// Asks the confirmation.
    private let prompts: any WindowPrompting
    /// The window the confirmation is asked on (the Settings window).
    private let host: () -> NSWindow?
    /// The line of the cache's use.
    package let usage = NSTextField(wrappingLabelWithString: AppCopy.mediaCacheMeasuring)
    /// Clear Media Cache….
    package let clearButton = NSButton(title: AppCopy.clearMediaCache, target: nil, action: nil)
    /// The automatic download limit's pop-up.
    package let limitPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    /// The automatic download limit the window's rows and galleries fetch under.
    private let limit: AutomaticDownloadLimit
    /// Keeps a chosen limit in the window's preferences.
    private let keepLimit: (Int64) -> Void
    /// The limits the pop-up offers, in bytes: nothing automatically, 1 MiB (the default), 5 MiB and 20 MiB.
    package static let limits: [Int64] = [0, 1_048_576, 5_242_880, 20_971_520]
    /// The pane's reads and clears.
    private let tasks = ModelTasks()
    /// Counts for tests and diagnostics.
    package private(set) var cleared = 0

    /// A pane over `caches`, confirming through `prompts` on the window `host` gives, choosing `limit` and keeping a
    /// choice through `keepLimit`.
    package init(
        caches: [DiskMediaCache], prompts: any WindowPrompting, host: @escaping () -> NSWindow?, limit: AutomaticDownloadLimit,
        keepLimit: @escaping (Int64) -> Void
    ) {
        self.caches = caches
        self.prompts = prompts
        self.host = host
        self.limit = limit
        self.keepLimit = keepLimit
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The use line and the clear button.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
        usage.frame = NSRect(x: 24, y: 120, width: 432, height: 44)
        usage.autoresizingMask = [.width, .minYMargin]
        clearButton.target = self
        clearButton.action = #selector(clearCache(_:))
        clearButton.setAccessibilityLabel(AppCopy.clearMediaCache)
        clearButton.frame = NSRect(x: 20, y: 80, width: 200, height: 28)
        clearButton.autoresizingMask = [.minYMargin]
        let limitLabel = NSTextField(labelWithString: AppCopy.automaticDownloadLabel)
        limitLabel.frame = NSRect(x: 24, y: 40, width: 220, height: 22)
        for bytes in Self.limits {
            limitPopUp.addItem(withTitle: AppCopy.automaticDownload(bytes))
        }
        limitPopUp.selectItem(at: Self.limits.firstIndex(of: limit.bytes) ?? 1)
        limitPopUp.target = self
        limitPopUp.action = #selector(chooseLimit(_:))
        limitPopUp.setAccessibilityLabel(AppCopy.automaticDownloadLabel)
        limitPopUp.frame = NSRect(x: 250, y: 36, width: 200, height: 28)
        container.addSubview(usage)
        container.addSubview(clearButton)
        container.addSubview(limitLabel)
        container.addSubview(limitPopUp)
        view = container
        measure()
    }

    /// The user chose an automatic download limit: rows and gallery cells asked for from now on fetch under it.
    @objc package func chooseLimit(_ sender: Any?) {
        let index = limitPopUp.indexOfSelectedItem
        guard Self.limits.indices.contains(index) else {
            return
        }
        limit.bytes = Self.limits[index]
        keepLimit(Self.limits[index])
    }

    /// Reads every cache's use by pool and shows the total.
    package func measure() {
        let caches = caches
        tasks.spawn { [weak self] in
            var total: Int64 = 0
            var failed = false
            for cache in caches {
                for pool in CachePool.allCases {
                    do {
                        total += try await cache.bytes(in: pool)
                    } catch {
                        failed = true
                    }
                }
            }
            self?.usage.stringValue = failed ? AppCopy.mediaCacheUnreadable : AppCopy.mediaCacheUse(total)
        }
    }

    /// Clear Media Cache…: asks, then deletes every cached file of every opened account.
    @objc package func clearCache(_ sender: Any?) {
        prompts.confirm(AppCopy.clearMediaCacheQuestion, on: host()) { [weak self] answer in
            guard case .confirmed = answer else {
                return
            }
            self?.clearConfirmed()
        }
    }

    /// The user confirmed the deletion.
    private func clearConfirmed() {
        let consent = DestructiveConsent(confirming: .mediaCache)
        let caches = caches
        tasks.spawn { [weak self] in
            for cache in caches {
                do {
                    try await cache.clear(consent)
                } catch {
                    Log.media.error("a media cache could not be cleared: \(String(describing: error), privacy: .public)")
                }
            }
            self?.cleared += 1
            self?.measure()
        }
    }
}

/// Settings › Calls (ES 1.8.11, 1.6.6): the camera the next call uses (audio follows the macOS defaults), and whether
/// Fabric may use the camera and the microphone, with the button that opens the pane where the user changes that;
/// reading the permission never asks for it.
package final class CallsPaneController: NSViewController {
    /// The account's camera choice.
    private let devices: CallDeviceChoice
    /// The connected cameras.
    private let cameras: [CameraDescription]
    /// The permissions.
    private let access: any CaptureAccessProvider
    /// Opens the privacy panes.
    private let systemSettings: any SystemSettingsOpening
    /// The camera pop-up: the system default first, then each connected camera.
    package let cameraPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    /// The camera permission's line.
    package let cameraAccess = NSTextField(labelWithString: "")
    /// The microphone permission's line.
    package let microphoneAccess = NSTextField(labelWithString: "")
    /// Opens Privacy & Security › Camera.
    package let cameraSettings = NSButton(title: AppCopy.openPrivacySettings, target: nil, action: nil)
    /// Opens Privacy & Security › Microphone.
    package let microphoneSettings = NSButton(title: AppCopy.openPrivacySettings, target: nil, action: nil)

    /// A pane choosing among `cameras` for `devices`, reading `access`, opening panes through `systemSettings`.
    package init(devices: CallDeviceChoice, cameras: [CameraDescription], access: any CaptureAccessProvider, systemSettings: any SystemSettingsOpening) {
        self.devices = devices
        self.cameras = cameras
        self.access = access
        self.systemSettings = systemSettings
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The camera choice and the two permission lines.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 220))
        let label = NSTextField(labelWithString: AppCopy.cameraLabel)
        label.frame = NSRect(x: 24, y: 172, width: 120, height: 22)
        cameraPopUp.addItem(withTitle: AppCopy.systemDefaultCamera)
        for camera in cameras {
            cameraPopUp.addItem(withTitle: camera.name)
        }
        if case .pinned(uniqueID: let id) = devices.camera, let index = cameras.firstIndex(where: { $0.uniqueID == id }) {
            cameraPopUp.selectItem(at: index + 1)
        }
        cameraPopUp.target = self
        cameraPopUp.action = #selector(chooseCamera(_:))
        cameraPopUp.setAccessibilityLabel(AppCopy.cameraLabel)
        cameraPopUp.frame = NSRect(x: 150, y: 168, width: 240, height: 28)
        cameraAccess.stringValue = AppCopy.access(.camera, access.authorization(for: .camera))
        cameraAccess.frame = NSRect(x: 24, y: 120, width: 300, height: 22)
        cameraSettings.target = self
        cameraSettings.action = #selector(openCameraSettings(_:))
        cameraSettings.frame = NSRect(x: 320, y: 116, width: 150, height: 28)
        microphoneAccess.stringValue = AppCopy.access(.microphone, access.authorization(for: .microphone))
        microphoneAccess.frame = NSRect(x: 24, y: 80, width: 300, height: 22)
        microphoneSettings.target = self
        microphoneSettings.action = #selector(openMicrophoneSettings(_:))
        microphoneSettings.frame = NSRect(x: 320, y: 76, width: 150, height: 28)
        [label, cameraPopUp, cameraAccess, cameraSettings, microphoneAccess, microphoneSettings].forEach(container.addSubview)
        view = container
    }

    /// The user chose a camera for the next call.
    @objc package func chooseCamera(_ sender: Any?) {
        let index = cameraPopUp.indexOfSelectedItem
        guard index > 0, cameras.indices.contains(index - 1) else {
            devices.select(.systemDefault)
            return
        }
        devices.select(.pinned(uniqueID: cameras[index - 1].uniqueID))
    }

    /// Opens Privacy & Security › Camera.
    @objc package func openCameraSettings(_ sender: Any?) {
        systemSettings.open(.cameraPrivacy)
    }

    /// Opens Privacy & Security › Microphone.
    @objc package func openMicrophoneSettings(_ sender: Any?) {
        systemSettings.open(.microphonePrivacy)
    }
}

/// A Settings pane whose content comes later or depends on an account: one line of state until the form is there.
package final class PaneSlotController: NSViewController {
    /// The line shown in place of the form.
    package let line = NSTextField(wrappingLabelWithString: "")
    /// The form, once shown.
    package private(set) var form: NSViewController?

    /// A slot showing `text`.
    package init(text: String) {
        line.stringValue = text
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The line, filling the pane until a form replaces it.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 400))
        line.textColor = LegacyStyle.color(.secondaryLabel)
        line.setAccessibilityRole(.staticText)
        line.frame = NSRect(x: 24, y: 180, width: 432, height: 40)
        line.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        container.addSubview(line)
        view = container
    }

    /// Shows `text` instead of a form.
    package func show(text: String) {
        form?.view.removeFromSuperview()
        form?.removeFromParent()
        form = nil
        line.stringValue = text
        line.isHidden = false
    }

    /// Shows `controller` filling the pane.
    package func show(form controller: NSViewController) {
        guard form !== controller else {
            return
        }
        form?.view.removeFromSuperview()
        form?.removeFromParent()
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.width, .height]
        view.addSubview(controller.view)
        form = controller
        line.isHidden = true
    }
}
