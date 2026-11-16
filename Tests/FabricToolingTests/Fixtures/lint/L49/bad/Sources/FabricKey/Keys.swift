import FabricCore

package struct RoomKey {
    let bytes: SecretBytes
}
private struct Bundle {
    var keys: [RoomKey]?
}
package struct Note: CustomStringConvertible {
    var key: RoomKey { fatalError() }
    var description: String { "note" }
}
import Foundation
package final class Controller: NSObject {
    let key: RoomKey
}

extension Bundle: CustomStringConvertible {
    var description: String { "bundle" }
}

package class BaseView: NSView {}

package final class RowView: BaseView {
    let key: RoomKey
}
