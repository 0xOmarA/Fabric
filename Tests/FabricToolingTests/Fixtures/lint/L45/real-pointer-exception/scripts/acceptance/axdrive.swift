import CoreGraphics
import Foundation

func otherPointer(point: CGPoint) {
    CGWarpMouseCursorPosition(point)
}

func realPointerAct(point: CGPoint, mayComeForward: Bool, awayMarker: String, pid: pid_t, owner: pid_t) {
    guard mayComeForward else { return }
    guard awayMarker.hasSuffix("/.build/owner-away"), FileManager.default.fileExists(atPath: awayMarker) else { return }
    let topmost: [String: Any] = [kCGWindowOwnerPID as String: Int(owner)]
    guard (topmost[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid else { return }
    CGWarpMouseCursorPosition(point)
}
