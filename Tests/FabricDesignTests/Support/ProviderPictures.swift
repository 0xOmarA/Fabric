import FabricMedia
import FabricTestHarness
import Foundation
import ImageIO

/// The pictures a server serves for its identity providers (`sso_login_flow.yaml`'s `icon`), drawn for the renders as
/// matrix.org's providers carry theirs: Fabric draws a provider's picture only when the server sends one, never from
/// `brand` (owner decision 16, answer 1), so a render with pictures needs a server that sends them.
enum ProviderPictures {
    /// The providers the renders picture.
    enum Mark {
        /// A four-colour ring with its bar, Google's colours.
        case google
        /// A black disc with a leaf, Apple's black.
        case apple
        /// A near-black disc, GitHub's.
        case github
        /// An orange diamond, GitLab's.
        case gitlab
    }

    /// The decoded picture of `mark`, 36 px square, painted pixel by pixel as the corpus paints its media.
    static func picture(_ mark: Mark) -> DecodedImage? {
        let bytes = CorpusFileBytes.png(width: 36, height: 36) { pixel in
            let dx = Double(pixel.x) - 17.5
            let dy = Double(pixel.y) - 17.5
            let distance = (dx * dx + dy * dy).squareRoot()
            let clear = CorpusColour(red: 0, green: 0, blue: 0, alpha: 0)
            switch mark {
            case .google:
                if dx > 0, abs(dy) < 3, distance < 16 {
                    return CorpusColour(red: 66, green: 133, blue: 244)
                }
                guard distance >= 9, distance < 16 else {
                    return clear
                }
                let angle = atan2(dy, dx) * 180 / .pi
                switch angle {
                case -40..<0: return clear
                case 0..<45: return CorpusColour(red: 66, green: 133, blue: 244)
                case 45..<135: return CorpusColour(red: 52, green: 168, blue: 83)
                case -135 ..< -40: return CorpusColour(red: 234, green: 67, blue: 53)
                default: return CorpusColour(red: 251, green: 188, blue: 5)
                }
            case .apple:
                let leaf = Double(pixel.x) > 18 && Double(pixel.x) < 24 && pixel.y < 7
                return distance < 13 && pixel.y > 6 || leaf ? CorpusColour(red: 0, green: 0, blue: 0) : clear
            case .github:
                return distance < 17 ? CorpusColour(red: 36, green: 41, blue: 46) : clear
            case .gitlab:
                return abs(dx) + abs(dy) < 17 ? CorpusColour(red: 226, green: 67, blue: 41) : clear
            }
        }
        guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return DecodedImage(image: image)
    }
}
