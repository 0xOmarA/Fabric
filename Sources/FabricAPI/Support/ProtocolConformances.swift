import FabricJSON
package import FabricProtocol

/// A push action reads and writes itself as JSON (`init(json:)` and `jsonValue()` of FabricProtocol); the
/// conformance lets the models of push-rule endpoints hold `[PushAction]` and encode them like any member.
extension PushAction: JSONCodable {}
