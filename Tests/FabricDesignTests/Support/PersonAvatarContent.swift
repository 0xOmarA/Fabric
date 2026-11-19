import FabricCore
import FabricUI

extension AvatarContent {
    /// A person's default avatar for a user ID a test writes as text; the neutral tile for text that is no user ID.
    static func person(_ id: String) -> AvatarContent {
        (try? UserId(id)).map { .defaultAvatar(userID: $0) } ?? .personNotKnown
    }
}
