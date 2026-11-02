package import FabricAPI
package import FabricCore
internal import os

/// The requests the sign-in page sends before anyone signs in (DESIGN 3.22.5): the registration probe that decides
/// Create Account…, and the identity provider pictures of its single sign-on buttons. Both are anonymous.
extension SignInFlows {
    /// The registration probe of the sign-in page: whether `homeserver` accepts new accounts through the legacy form.
    package func probeRegistration(on homeserver: HomeserverURL, whenOffline: OfflineBehavior) async -> RegistrationProbeAnswer {
        await RegistrationProbe(sender: sender).probe(on: homeserver, whenOffline: whenOffline)
    }

    /// The picture of an identity provider, `icon`, read from `homeserver` through the unauthenticated thumbnail the
    /// spec names for IdP icons (`MediaLocator.identityProviderIcon(_:)`), with no access token. Any failure (a 404,
    /// a refusal, a lost connection) is `.unavailable`: the button then shows the name alone.
    package func identityProviderIcon(_ icon: MxcUri, on homeserver: HomeserverURL) async -> IdentityProviderIconFetch {
        let received: Received<MediaContent>
        do throws(NetworkFailure) {
            received = try await sender.read(
                MediaLocator.identityProviderIcon(icon), scope: .anonymous(homeserver),
                options: ReadOptions(base: SendOptions(priority: .visible, whenOffline: .failImmediately, trace: .random())))
        } catch {
            Log.identity.info("identity provider picture not fetched: \(String(describing: error), privacy: .public)")
            return .unavailable
        }
        do throws(ResponseDecodingError) {
            let bytes = try ResponseDecoding.bytes(of: received.value.body)
            return bytes.isEmpty ? .unavailable : .fetched(bytes)
        } catch {
            Log.identity.info("identity provider picture unreadable")
            return .unavailable
        }
    }
}

/// What fetching an identity provider's picture gave: its bytes, which the page decodes, or nothing to draw.
package enum IdentityProviderIconFetch: Sendable, Equatable {
    /// The thumbnail's bytes, not yet known to be an image.
    case fetched([UInt8])
    /// No picture: the fetch failed or answered nothing.
    case unavailable
}
