import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import QuartzCore

/// The still pictures the call renders show in place of video (DESIGN.md 3.25.12: "renders use still images in place of
/// video"): a person in front of a wall for a camera, and a document window for a shared screen. They are drawn here, so
/// no capture of anyone and no reference picture is read.
@MainActor
enum CallStills {
    /// A head-and-shoulders picture of a person, `seed` choosing the wall, the skin and the clothes.
    static func person(seed: Int, size: CGSize = CGSize(width: 1280, height: 720)) -> NSImage {
        let walls: [(NSColor, NSColor)] = [
            (NSColor(srgbRed: 0.80, green: 0.74, blue: 0.66, alpha: 1), NSColor(srgbRed: 0.55, green: 0.48, blue: 0.42, alpha: 1)),
            (NSColor(srgbRed: 0.38, green: 0.52, blue: 0.60, alpha: 1), NSColor(srgbRed: 0.16, green: 0.24, blue: 0.30, alpha: 1)),
        ]
        let skins = [NSColor(srgbRed: 0.87, green: 0.68, blue: 0.55, alpha: 1), NSColor(srgbRed: 0.62, green: 0.44, blue: 0.33, alpha: 1)]
        let shirts = [NSColor(srgbRed: 0.20, green: 0.32, blue: 0.52, alpha: 1), NSColor(srgbRed: 0.72, green: 0.30, blue: 0.24, alpha: 1)]
        let hair = [NSColor(srgbRed: 0.18, green: 0.12, blue: 0.10, alpha: 1), NSColor(srgbRed: 0.10, green: 0.08, blue: 0.08, alpha: 1)]
        let wall = walls[seed % walls.count]
        return NSImage(size: size, flipped: false) { rect in
            NSGradient(starting: wall.0, ending: wall.1)?.draw(in: rect, angle: -70)
            NSColor(white: 1, alpha: 0.10).setFill()
            NSBezierPath(roundedRect: CGRect(x: rect.width * 0.08, y: rect.height * 0.45, width: rect.width * 0.18, height: rect.height * 0.42), xRadius: 6, yRadius: 6).fill()
            let centre = rect.width * (seed.isMultiple(of: 2) ? 0.52 : 0.46)
            let shoulders = NSBezierPath(
                roundedRect: CGRect(x: centre - rect.width * 0.24, y: -rect.height * 0.12, width: rect.width * 0.48, height: rect.height * 0.46),
                xRadius: rect.width * 0.14, yRadius: rect.width * 0.14)
            shirts[seed % shirts.count].setFill()
            shoulders.fill()
            skins[seed % skins.count].setFill()
            NSBezierPath(rect: CGRect(x: centre - rect.width * 0.045, y: rect.height * 0.28, width: rect.width * 0.09, height: rect.height * 0.12)).fill()
            let head = CGRect(x: centre - rect.height * 0.17, y: rect.height * 0.36, width: rect.height * 0.34, height: rect.height * 0.42)
            hair[seed % hair.count].setFill()
            NSBezierPath(ovalIn: head.insetBy(dx: -rect.height * 0.02, dy: -rect.height * 0.02).offsetBy(dx: 0, dy: rect.height * 0.03)).fill()
            skins[seed % skins.count].setFill()
            NSBezierPath(ovalIn: head).fill()
            return true
        }
    }

    /// A shared screen: a document window with a sidebar and lines of text on a desktop.
    static func screen(size: CGSize = CGSize(width: 1440, height: 900)) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            NSGradient(
                starting: NSColor(srgbRed: 0.24, green: 0.36, blue: 0.62, alpha: 1), ending: NSColor(srgbRed: 0.46, green: 0.30, blue: 0.56, alpha: 1))?
                .draw(in: rect, angle: -40)
            let window = rect.insetBy(dx: rect.width * 0.08, dy: rect.height * 0.08)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: window, xRadius: 14, yRadius: 14).fill()
            NSColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1).setFill()
            NSBezierPath(rect: CGRect(x: window.minX, y: window.minY, width: window.width * 0.22, height: window.height - 40)).fill()
            NSColor(srgbRed: 0.90, green: 0.90, blue: 0.92, alpha: 1).setFill()
            NSBezierPath(rect: CGRect(x: window.minX, y: window.maxY - 40, width: window.width, height: 40)).fill()
            for (index, colour) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                colour.setFill()
                NSBezierPath(ovalIn: CGRect(x: window.minX + 16 + CGFloat(index) * 20, y: window.maxY - 26, width: 12, height: 12)).fill()
            }
            NSColor(srgbRed: 0.20, green: 0.22, blue: 0.26, alpha: 1).setFill()
            NSBezierPath(rect: CGRect(x: window.minX + window.width * 0.28, y: window.maxY - 110, width: window.width * 0.4, height: 22)).fill()
            NSColor(srgbRed: 0.72, green: 0.74, blue: 0.78, alpha: 1).setFill()
            for line in 0..<14 {
                let width = window.width * (line % 4 == 3 ? 0.38 : 0.62)
                NSBezierPath(rect: CGRect(x: window.minX + window.width * 0.28, y: window.maxY - 160 - CGFloat(line) * 30, width: width, height: 10)).fill()
            }
            for line in 0..<8 {
                NSBezierPath(rect: CGRect(x: window.minX + 18, y: window.maxY - 80 - CGFloat(line) * 28, width: window.width * 0.14, height: 9)).fill()
            }
            return true
        }
    }
}

/// A view drawing a still picture as video draws, aspect fill or aspect fit.
final class StillView: NSView {
    /// A view drawing `image`, filling (`fill`) or fitting its bounds.
    init(image: NSImage, fill: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contents = image
        layer?.contentsGravity = fill ? .resizeAspectFill : .resizeAspect
        layer?.masksToBounds = true
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }
}

/// Call pictures from stills: the peer's camera, its shared screen, this side's camera and its shared content.
@MainActor
final class StillCallSurfaces: CallVideoSurfaces {
    /// The peer's camera.
    func remoteVideo(for session: MediaSessionID) -> NSView? {
        StillView(image: CallStills.person(seed: 0), fill: true)
    }

    /// This side's camera.
    func localPreview(for session: MediaSessionID) -> CALayer? {
        let layer = CALayer()
        layer.contents = CallStills.person(seed: 1, size: CGSize(width: 640, height: 400))
        layer.contentsGravity = .resizeAspectFill
        return layer
    }

    /// No sampling in a render.
    func setQualitySampling(_ visibility: WindowVisibility, for session: MediaSessionID) {}

    /// The peer's shared screen.
    func remoteScreen(for session: MediaSessionID) -> NSView? {
        StillView(image: CallStills.screen(), fill: false)
    }

    /// This side's shared content.
    func screenPreview(for session: MediaSessionID) -> CALayer? {
        let preview = CALayer()
        preview.contents = CallStills.screen(size: CGSize(width: 800, height: 500))
        preview.contentsGravity = .resizeAspect
        return preview
    }
}

/// Names the call renders show: "Ava Chen" for the peer (DESIGN.md 3.25's fictional peer).
struct StillCallLabels: CallLabels {
    /// "Ava Chen".
    func name(of counterpart: CallCounterpart, in room: RoomId) -> UserText {
        UserText("Ava Chen")
    }

    /// The user's own default avatar on their tile.
    func ownAvatar() -> AvatarContent? {
        .person("@noor:example.org")
    }
}

/// Call actions a render never presses.
struct InertCallActions: CallActions {
    /// Nothing.
    func answer(_ call: CallKey, withCamera: Bool) async {}
    /// Nothing.
    func decline(in room: RoomId) async {}
    /// Nothing.
    func hangUp(in room: RoomId) async {}
    /// Nothing.
    func setMute(_ track: LocalTrackKind, _ state: MuteState, in room: RoomId) async {}
    /// Nothing.
    func setHold(_ held: Bool, in room: RoomId) async -> MediaChangeOutcome { .changed }
    /// Nothing.
    func sendTone(_ tone: DialTone, in room: RoomId) async -> ToneOutcome {
        .taken
    }
    /// Nothing.
    func turnOnCamera(in room: RoomId) async -> MediaChangeOutcome { .changed }
    /// Nothing.
    func setSharing(_ sharing: Bool, in room: RoomId) async -> ShareChange { .done }
    /// Nothing.
    func callBack(in room: RoomId) async -> CallBackOutcome { .placed }
}
