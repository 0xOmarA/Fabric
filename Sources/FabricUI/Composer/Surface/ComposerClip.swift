internal import AppKit
internal import AVKit
internal import FabricCallMedia
internal import FabricStrings

/// The system recording controls own start and stop. Only a completed clip becomes an unsent attachment.
@MainActor
final class ComposerClip: NSObject, AVCaptureViewDelegate, AVCaptureFileOutputRecordingDelegate {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    private lazy var session = AVCaptureSession()
    private let video: Bool
    private var cancelled = false
    private var output: AVCaptureFileOutput?
    private let finished: (URL?) -> Void

    init(video: Bool, finished: @escaping (URL?) -> Void) {
        self.video = video
        self.finished = finished
    }

    func show(in window: NSWindow) async {
        guard !cancelled else { return }
        guard SystemDeviceGate.standing(of: .main) == .allowed else {
            fail("Recording is unavailable in this sandbox.", in: window)
            return
        }
        let types: [AVMediaType] = video ? [.video, .audio] : [.audio]
        for type in types {
            let allowed = await AVCaptureDevice.requestAccess(for: type)
            guard !cancelled else { return }
            guard allowed,
                  let device = AVCaptureDevice.default(for: type), let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                fail("Check camera and microphone access in System Settings.", in: window)
                return
            }
            session.addInput(input)
        }
        let file: AVCaptureFileOutput = video ? AVCaptureMovieFileOutput() : AVCaptureAudioFileOutput()
        guard session.canAddOutput(file) else {
            fail("This device cannot record a clip.", in: window)
            return
        }
        session.addOutput(file)
        output = file
        let capture = AVCaptureView(frame: CGRect(x: 0, y: 48, width: 480, height: video ? 300 : 72))
        capture.setSession(session, showVideoPreview: video, showAudioPreview: true)
        capture.delegate = self
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClip))
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = CGRect(x: 368, y: 8, width: 100, height: 32)
        panel.title = video ? L10n.composerRecordVideo() : L10n.composerRecordAudio()
        panel.setContentSize(CGSize(width: 480, height: capture.frame.maxY))
        panel.contentView?.addSubview(capture)
        panel.contentView?.addSubview(cancel)
        window.beginSheet(panel)
        session.startRunning()
    }

    private func fail(_ message: String, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = video ? "Cannot record video clip" : "Cannot record audio clip"
        alert.informativeText = message
        alert.beginSheetModal(for: window) { _ in }
        finished(nil)
    }

    @objc func cancelClip() {
        guard !cancelled else { return }
        cancelled = true
        output?.stopRecording()
        end(nil)
    }

    private func end(_ url: URL?) {
        if session.isRunning { session.stopRunning() }
        panel.sheetParent?.endSheet(panel)
        finished(url)
    }

    func captureView(_ captureView: AVCaptureView, startRecordingTo fileOutput: AVCaptureFileOutput) {
        let name = "Clip-" + UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name).appendingPathExtension(video ? "mov" : "m4a")
        if let audio = fileOutput as? AVCaptureAudioFileOutput {
            audio.startRecording(to: url, outputFileType: .m4a, recordingDelegate: self)
        } else if let movie = fileOutput as? AVCaptureMovieFileOutput {
            movie.startRecording(to: url, recordingDelegate: self)
        }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
                                from connections: [AVCaptureConnection], error: (any Error)?) {
        let failed = error != nil
        Task { @MainActor in
            if cancelled || failed { try? FileManager.default.removeItem(at: url) }
            guard !cancelled else { return }
            let parent = panel.sheetParent
            end(failed ? nil : url)
            if failed, let parent {
                let alert = NSAlert()
                alert.messageText = "The clip could not be saved."
                alert.beginSheetModal(for: parent) { _ in }
            }
        }
    }
}
