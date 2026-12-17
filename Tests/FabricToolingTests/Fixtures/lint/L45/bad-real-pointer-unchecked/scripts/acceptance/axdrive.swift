import CoreGraphics
import Foundation

func otherPointer(point: CGPoint) {
    CGWarpMouseCursorPosition(point)
}

func realPointerAct(point: CGPoint, mayComeForward: Bool, pid: pid_t, owner: pid_t) {
    guard mayComeForward else { return }
    let topmost: [String: Any] = [kCGWindowOwnerPID as String: Int(owner)]
    guard (topmost[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid else { return }
    CGWarpMouseCursorPosition(point)
}
