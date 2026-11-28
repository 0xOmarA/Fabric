package import AppKit
internal import AVKit
package import FabricCallMedia
package import FabricVoIP
package import QuartzCore

/// Whether the call window can be seen, which decides whether the engine samples call quality (ES 1.6.6:
/// statistics every 2 s only while the call window is visible).
nonisolated package enum WindowVisibility: Sendable, Equatable {
    /// The window is on screen.
    case visible
    /// The window is closed, minimised or hidden.
    case hidden
}

/// Where the call window gets its pictures and what it tells the engine about itself.
///
/// The remote picture is a Metal view that WebRTC renders into and the local preview is the layer of the
/// camera's capture session; both belong to one media session. The protocol keeps WebRTC out of FabricUI
/// (backbone G5): the window sees an `NSView` and a `CALayer`, and the engine adapter below is the only code
/// that names the engine.
package protocol CallVideoSurfaces {
    /// The view rendering the remote video of `session`, when the engine has one.
    func remoteVideo(for session: MediaSessionID) -> NSView?
    /// The layer showing what the camera of `session` captures, when the call sends camera video.
    func localPreview(for session: MediaSessionID) -> CALayer?
    /// Starts or stops quality sampling for `session`.
    func setQualitySampling(_ visibility: WindowVisibility, for session: MediaSessionID)
    /// The view rendering the peer's shared screen of `session`, aspect fit, when the engine has one.
    func remoteScreen(for session: MediaSessionID) -> NSView?
    /// The view previewing the content this side shares in `session`, when the engine has one.
    func screenPreview(for session: MediaSessionID) -> NSView?
}

extension CallVideoSurfaces {
    /// No view: the engine draws the peer's share into its one remote view.
    package func remoteScreen(for session: MediaSessionID) -> NSView? {
        nil
    }

    /// No view: the engine has no preview of the shared content, so the share preview tile shows `callStage`.
    package func screenPreview(for session: MediaSessionID) -> NSView? {
        nil
    }
}

/// The pictures of `WebRTCCallEngine`.
package struct EngineVideoSurfaces: CallVideoSurfaces {
    /// The engine, which lives on the main actor like the window.
    private let engine: WebRTCCallEngine

    /// Surfaces over `engine`.
    package init(engine: WebRTCCallEngine) {
        self.engine = engine
    }

    /// A new renderer attached to the session's remote video; it stays attached until the session ends, when the
    /// engine releases its track wrappers.
    package func remoteVideo(for session: MediaSessionID) -> NSView? {
        do {
            return try engine.remoteVideoView(for: session)
        } catch {
            return nil
        }
    }

    /// A new renderer attached to the session's remote shared screen, which never draws in the camera's view.
    package func remoteScreen(for session: MediaSessionID) -> NSView? {
        do {
            return try engine.remoteVideoView(for: session, view: .screenShare)
        } catch {
            return nil
        }
    }

    /// A preview layer over the camera's capture session.
    package func localPreview(for session: MediaSessionID) -> CALayer? {
        let preview: LocalPreview
        do {
            preview = try engine.localPreview(for: session)
        } catch {
            return nil
        }
        switch preview {
        case .camera(let capture):
            let layer = AVCaptureVideoPreviewLayer(session: capture)
            layer.videoGravity = .resizeAspectFill
            return layer
        case .frames(let layer):
            return layer
        case .unavailable:
            return nil
        }
    }

    /// Forwards the window's visibility to the engine's sampler.
    package func setQualitySampling(_ visibility: WindowVisibility, for session: MediaSessionID) {
        switch visibility {
        case .visible: engine.setStatisticsSampling(.whileVisible, for: session)
        case .hidden: engine.setStatisticsSampling(.paused, for: session)
        }
    }
}
