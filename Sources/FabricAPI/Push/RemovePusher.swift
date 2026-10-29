package import FabricJSON

/// `postPusher` with `"kind": null`, the request that deletes a pusher (`pusher.yaml`: "If `kind` is `null`, the pusher
/// with this `app_id` and `pushkey` for this user is deleted"; DC 12.1, PN pusher removal).
///
/// The generated `PostPusher` models `kind` as a string, as it is for every create or update, so it cannot say `null`;
/// this type sends exactly `{"app_id", "pushkey", "kind": null}`, the key present with a JSON null, never left out. It is
/// the same operation as `PostPusher` and shares its metadata.
///
/// `POST /_matrix/client/v3/pushers/set`
///
/// ```swift
/// _ = try await sender.send(RemovePusher(appId: "com.example.app.ios", pushkey: key), scope: scope, options: options)
/// ```
package struct RemovePusher: SpecEndpoint, Equatable {
    /// The empty success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = PostPusher.operation
    /// The HTTP method.
    package static let method = PostPusher.method
    /// How the operation authenticates.
    package static let auth = PostPusher.auth
    /// Repeating a deletion deletes nothing more.
    package static let effect = PostPusher.effect
    /// The coordinator pool the request belongs to.
    package static let rateClass = PostPusher.rateClass
    /// The prefix family of the path.
    package static let base = PostPusher.base
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = PostPusher.pathTemplate

    /// The application of the pusher.
    package let appId: String
    /// The pusher's key, as the server listed it.
    package let pushkey: String

    /// The deletion of the pusher of `appId` with `pushkey`.
    package init(appId: String, pushkey: String) {
        self.appId = appId
        self.pushkey = pushkey
    }

    /// `/pushers/set`.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("pushers"), .literal("set")])
    }

    /// No query.
    package var query: [QueryItem] {
        []
    }

    /// `{"app_id", "pushkey", "kind": null}`.
    package var body: RequestBody {
        .json(
            EncodedJSON(
                .object(
                    JSONObject(members: [
                        JSONObject.Member(key: "app_id", value: .string(appId)), JSONObject.Member(key: "pushkey", value: .string(pushkey)),
                        JSONObject.Member(key: "kind", value: .null),
                    ]))))
    }

    /// The standard deadlines.
    package var timeout: TimeoutProfile {
        .standard
    }

    /// Decodes the empty object the server answers.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}
