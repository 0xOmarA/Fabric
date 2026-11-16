# The types that hold a secret, read from the symbol graphs the debug build writes (scripts/check-unloggable.sh).
#
# Input: every graph of the build folder (`<Module>.symbols.json` and the `<Module>@<Other>.symbols.json` graphs of
# extensions to other modules' types), slurped with `jq -s`. `$sources` is the repository's Sources folder as a
# `file://` prefix; `$skip` a regular expression of module names left out (test support).
#
# A secret is held by:
# - the roots: every type declared in Sources/FabricCore/Secrets (SecretBytes, which every key, ratchet and seed lives
#   in, the token and passphrase wrappers, and UserText), and CryptoKit's SymmetricKey and private keys;
# - every type with a stored instance property or an enum case whose declared type names a holder anywhere in it
#   (`SecretBytes`, `[SecretBytes]`, `SecretBytes?`, `[Room: Holder]`, a generic argument, a closure's parameter), to a
#   fixed point. A stored property is a `let`, or a `var` whose declaration has no accessor list (`{ get }`,
#   `{ get set }`); a computed property returning a holder does not make its type a holder. UserText is checked itself
#   but spreads to nothing: a type holding what a person wrote is not key material.
#
# Output, one line per holder of a module not matching `$skip`, sorted by module and name:
# `<Module>\t<Type.Path>\t<named|unnamed>\t<printable conformances, comma separated, or ->\t<file>:<line>\t<objc|swift>`,
# `objc` for a subclass of an Objective-C class.
# `named`: a snippet in another file can name the type (`@testable import`): every type on its path is internal or
# wider and none is generic. `unnamed`: private, fileprivate or generic, so only its conformances can be read. The
# printable conformances are those that let a value into a log line or out as text: CustomStringConvertible,
# CustomDebugStringConvertible, LosslessStringConvertible, TextOutputStreamable, Encodable, PublicLogValue and a
# subclass of an Objective-C class (NSObject below it, directly or through Swift superclasses), declared on the type, a
# superclass or an extension of either in any module. A subclass of NSObject prints its
# class name and address, so it counts as printable only when it or a Swift superclass declares `description` or
# `debugDescription`.

def types: ["swift.struct", "swift.enum", "swift.class", "swift.actor"];

def keywords: [.declarationFragments[]? | select(.kind == "keyword") | .spelling];

def stored:
    (.kind.identifier == "swift.enum.case")
    or (.kind.identifier == "swift.property" and (keywords | index("get") | not) and (keywords | index("set") | not));

# CryptoKit's key types whose value is secret: `SymmetricKey` and each curve's `PrivateKey`.
def cryptokit_secret:
    startswith("s:9CryptoKit") and (test("12SymmetricKeyV$") or test("10PrivateKeyV$"));

def printable: {
    "s:s23CustomStringConvertibleP": "CustomStringConvertible",
    "s:s28CustomDebugStringConvertibleP": "CustomDebugStringConvertible",
    "s:s25LosslessStringConvertibleP": "LosslessStringConvertible",
    "s:s20TextOutputStreamableP": "TextOutputStreamable",
    "s:SE": "Encodable",
    "s:10FabricCore14PublicLogValueP": "PublicLogValue",
    "c:objc(cs)NSObject": "NSObject"
};

def rank: {"private": 0, "fileprivate": 1, "internal": 2, "package": 3, "public": 4, "open": 5}[.] // 0;

[.[] | .module.name as $module | .symbols[] | . + {module: $module}] as $symbols
| [.[] | .relationships[]?] as $relations
| ($symbols | map(select(.kind.identifier as $k | types | index($k)))) as $types
| ($types | map({key: .identifier.precise, value: .}) | from_entries) as $byId
| ($types | map({key: (.module + "|" + (.pathComponents | join("."))), value: .}) | from_entries) as $byPath
# extension block USR -> the extended type's USR
| ($relations | map(select(.kind == "extensionTo") | {key: .source, value: .target}) | from_entries) as $extended
# type USR -> the printable protocols it conforms to, or NSObject it inherits from
| (reduce ($relations[] | select((.kind == "conformsTo" and printable[.target] != null)
            or (.kind == "inheritsFrom" and (.target | startswith("c:objc(cs)"))))) as $r ({};
        .[$extended[$r.source] // $r.source] += [if $r.kind == "inheritsFrom" then "NSObject" else printable[$r.target] end])) as $prints
# class USR -> its superclass's USR (a Swift class, or an Objective-C one: `c:objc(cs)...`)
| ($relations | map(select(.kind == "inheritsFrom") | {key: ($extended[.source] // .source), value: .target}) | from_entries) as $superclass
# type USR -> the names of its members, for `description` overrides of NSObject subclasses
| (reduce ($relations[] | select(.kind == "memberOf")) as $r ({}; .[$extended[$r.target] // $r.target] += [$r.source])) as $memberIds
| ($symbols | map({key: .identifier.precise, value: (.pathComponents | last)}) | from_entries) as $memberName
# member USR -> the type USRs named in its declaration, for every stored member
| ($symbols | map(select(stored) | {key: .identifier.precise,
        value: [.declarationFragments[]? | select(.kind == "typeIdentifier") | .preciseIdentifier // empty]})
    | from_entries) as $named
# type USR -> the type USRs its stored members name
| (reduce ($relations[] | select(.kind == "memberOf" and $named[.source] != null and $byId[.target] != null)) as $r ({};
        .[$r.target] += $named[$r.source])) as $holds
| ($types | map(select((.location.uri // "") | startswith($sources + "/FabricCore/Secrets/"))) | map(.identifier.precise)) as $roots
| ($roots | map(select($byId[.].pathComponents != ["UserText"]))) as $seeds
| {set: ($seeds | map({key: ., value: true}) | from_entries), changed: true}
| until(.changed | not;
    .set as $set
    | ($holds | to_entries | map(select($set[.key] | not)
        | select(.value | any(. as $u | ($set[$u] // false) or ($u | cryptokit_secret))) | .key)) as $new
    | {set: ($set + ($new | map({key: ., value: true}) | from_entries)), changed: ($new | length > 0)})
| [(.set + ($roots | map({key: ., value: true}) | from_entries)) | keys[] | $byId[.] | select(.module | test($skip) | not)]
| sort_by(.module, (.pathComponents | join(".")))[]
| . as $type
# the type and its superclasses, so a subclass of a Swift class that subclasses NSView is an Objective-C class, and what
# a superclass declares (a printable conformance, a `description`) counts for it
| [.identifier.precise | recurse($superclass[.] // empty)] as $lineage
| ([$lineage[] | ($prints[.] // [])[]] | unique) as $printsAll
| ([$lineage[] | ($memberIds[.] // [])[] | $memberName[.]] | any(. == "description" or . == "debugDescription")) as $describes
# the type and every type it is nested in
| [range(1; (.pathComponents | length) + 1) as $n | $byPath[$type.module + "|" + ($type.pathComponents[:$n] | join("."))] // empty] as $path
| ($path | all((.accessLevel | rank) >= 2 and ((.swiftGenerics.parameters // []) | length) == 0)) as $nameable
| [.module, (.pathComponents | join(".")), (if $nameable then "named" else "unnamed" end),
   ($printsAll
    | if index("NSObject") and ($describes | not)
      then map(select(. != "NSObject" and . != "CustomStringConvertible" and . != "CustomDebugStringConvertible")) else . end
    | if length == 0 then "-" else join(",") end),
   ((.location.uri | ltrimstr($sources + "/")) + ":" + ((.location.position.line + 1) | tostring)),
   (if $printsAll | index("NSObject") then "objc" else "swift" end)]
| @tsv
