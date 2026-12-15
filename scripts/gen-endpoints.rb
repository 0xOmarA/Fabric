#!/usr/bin/env ruby
# frozen_string_literal: true
# Matrix examples and documentation are adapted under Tests/Fixtures/spec/LICENSE and NOTICE.

# Generates FabricAPI's endpoint types and the checked-in spec fixtures from the Matrix specification
# (PLAN W2.1, ES 1.2.1; owned by W2.1): every operation of `data/api/client-server` and of `data/api/identity`
# (the Identity Service API, ES 1.2.8, PLAN 2.3). Identity operations get type names prefixed `Identity`,
# `OperationID` cases prefixed `identity` with raw values `identity.<operationId>`, and the
# `AuthRequirement.identityToken` requirement whenever the spec lets them carry a token, so no identity
# request can ever be sent with the homeserver's token.
#
# Usage:
#   scripts/gen-endpoints.rb [--spec DIR]                write Sources/FabricAPI/{Endpoints,Models,Generated}
#                                                        and Tests/Fixtures/spec/*.json
#   scripts/gen-endpoints.rb [--spec DIR] --manifest     print manifest.json to standard output
#   scripts/gen-endpoints.rb [--spec DIR] --error-codes  print error-codes.json to standard output
#   scripts/gen-endpoints.rb [--spec DIR] --examples     print examples.json to standard output
#
# The spec checkout defaults to $FABRIC_SPEC_DIR, else <repository>/.tools/matrix-spec. The script uses only
# the system Ruby (Psych) and keeps every decision that is not in the OpenAPI files (effect classes, rate
# classes, authentication overrides, type overrides) in the tables below, so a spec update shows up as a
# failing stamp test and a regenerated diff, never as silent drift.

require 'fileutils'
require 'json'
require 'optparse'
require 'set'
require 'yaml'

unless [].respond_to?(:filter_map)
  # The system Ruby of macOS is 2.6, which predates `Enumerable#filter_map`.
  module Enumerable
    def filter_map
      each_with_object([]) do |element, result|
        value = yield(element)
        result << value if value
      end
    end
  end
end

REPOSITORY = File.expand_path('..', __dir__)
SPEC_VERSION = 'v1.19'

# ---------------------------------------------------------------------------------------------------------
# Decisions that are not in the OpenAPI files (ES 3.1).
# ---------------------------------------------------------------------------------------------------------

# Operations whose repetition may duplicate or alter the effect (ES 1.2.1 `nonIdempotentWrite`).
# `postRoomKeysVersion` creates a new backup version on every call, so it is classified by what it does and
# not by the key_backup row of ES 3.1, which lumps the file as idempotent.
NON_IDEMPOTENT = %w[
  createRoom register login refresh uploadContent createContent claimKeys upgradeRoom generateLoginToken
  requestOpenIdToken defineFilter requestTokenTo3PIDEmail requestTokenTo3PIDMSISDN
  requestTokenToResetPasswordEmail requestTokenToResetPasswordMSISDN requestTokenToRegisterEmail
  requestTokenToRegisterMSISDN reportRoom reportEvent reportUser pingAppservice postRoomKeysVersion
  identity.registerAccount identity.emailRequestTokenV2 identity.msisdnRequestTokenV2 identity.storeInviteV2
  identity.blindlySignStuffV2
].freeze

# POSTs the spec defines as queries (no server-side effect).
POST_QUERIES = %w[queryKeys search queryPublicRooms searchUserDirectory identity.lookupUsersV2].freeze

# Rate class by spec file; operations of the other files are `fetch` when they only read (the POST queries
# included) and `send` otherwise.
RATE_BY_FILE = {
  'sync' => 'sync',
  'message_pagination' => 'pagination', 'relations' => 'pagination', 'threads_list' => 'pagination',
  'event_context' => 'pagination', 'peeking_events' => 'pagination',
  'keys' => 'keys', 'cross_signing' => 'keys', 'key_backup' => 'keys', 'to_device' => 'keys',
  'list_joined_rooms' => 'maintenance', 'search' => 'maintenance',
  'login' => 'authentication', 'logout' => 'authentication', 'refresh' => 'authentication',
  'registration' => 'authentication', 'registration_tokens' => 'authentication',
  'versions' => 'authentication', 'wellknown' => 'authentication', 'whoami' => 'authentication',
  'oauth_server_metadata' => 'authentication', 'password_management' => 'authentication',
  'identity/versions' => 'authentication', 'identity/v2_ping' => 'authentication',
  'identity/v2_auth' => 'authentication', 'identity/v2_terms' => 'authentication'
}.freeze

# Rate class by operation, where the file default is wrong.
RATE_BY_OPERATION = {
  # The public GET lists sign-in methods alongside auth metadata. The POST still uses the single authentication slot.
  'getLoginFlows' => 'fetch',
  'uploadContent' => 'mediaUpload', 'uploadContentToMXC' => 'mediaUpload', 'createContent' => 'mediaUpload',
  'getContent' => 'mediaDownload', 'getContentOverrideName' => 'mediaDownload',
  'getContentThumbnail' => 'mediaDownload', 'getUrlPreview' => 'mediaDownload',
  'getContentAuthed' => 'mediaDownload', 'getContentOverrideNameAuthed' => 'mediaDownload',
  'getContentThumbnailAuthed' => 'mediaDownload', 'getUrlPreviewAuthed' => 'mediaDownload'
}.freeze

# Authentication where the OpenAPI `security` does not say what the design does (ES 1.2.1). `getVersions` is not
# here: its `security` (`{}`, accessTokenQuery, accessTokenBearer) already makes it `optionalToken`, which
# versions.yaml:37-40 asks for ("clients should include authentication in the request to get all the features
# available for the logged-in user"), so an account-scoped refresh carries the token and discovery before
# sign-in, which is anonymous, does not.
AUTH_OVERRIDES = {
  'getPublicRooms' => 'optionalToken', 'getUserProfile' => 'optionalToken',
  'getProfileField' => 'optionalToken', 'getRoomSummary' => 'optionalToken'
}.freeze

# POST and PUT operations that send no body although they are writes, by API, keyed the way the generator
# names the API it reads. Every other POST or PUT without a spec `requestBody` sends the empty JSON object
# `{}` with `Content-Type: application/json`: client-server-api/_index.md:31-43 says "All `POST` and `PUT`
# endpoints, with the exception of those listed below, require the client to supply a request body containing
# a (potentially empty) JSON object", and lists the media uploads (which have file bodies) and
# `POST /logout` and `POST /logout/all` ("which take an empty request body"). identity-service-api.md:41-45
# states the same rule with `POST /_matrix/identity/v2/account/logout` (operation `logout`) as its only
# exception, so an identity-service generator applies `EmptyObjectBody.required?` with the `identity` row.
BODYLESS_WRITES = {
  'client-server' => %w[logout logout_all].freeze,
  'identity' => %w[logout].freeze
}.freeze

# The spec rule above as one predicate, so every generator of a Matrix HTTP API applies it the same way.
module EmptyObjectBody
  # Whether an operation of `api` with `method` and `operation_id` and no spec request body sends `{}`.
  def self.required?(api:, method:, operation_id:)
    %w[POST PUT].include?(method) && !BODYLESS_WRITES.fetch(api).include?(operation_id)
  end
end

# Timeout profile by operation (`.standard` otherwise).
TIMEOUT_BY_OPERATION = {
  'getWellknown' => '.discovery', 'getVersions' => '.discovery', 'getAuthMetadata' => '.discovery',
  'getLoginFlows' => '.discovery',
  'uploadContent' => '.transfer', 'uploadContentToMXC' => '.transfer',
  'getContent' => '.transfer', 'getContentOverrideName' => '.transfer', 'getContentThumbnail' => '.transfer',
  'getContentAuthed' => '.transfer', 'getContentOverrideNameAuthed' => '.transfer',
  'getContentThumbnailAuthed' => '.transfer',
  'identity.getVersions' => '.discovery', 'identity.pingV2' => '.discovery',
  'refresh' => '.tokenRotation'
}.freeze

# Operations that take their timeout profile as a stored parameter: the sync engine chooses it per request
# (DC 6.3 step 3) and `/state` of a large room is a computed request (ES 1.2.1).
PROFILE_PARAMETER = {
  'sync' => { default: nil },
  'getRoomState' => { default: '.computed(attempt: 0)' }
}.freeze

# Swift type of a path or query parameter whose schema is a plain string, by operation then name.
PARAMETER_TYPES = {
  'sync.since' => 'SyncToken', 'getRoomEvents.from' => 'PaginationToken', 'getRoomEvents.to' => 'PaginationToken',
  'getRelatingEvents.from' => 'PaginationToken', 'getRelatingEvents.to' => 'PaginationToken',
  'getRelatingEventsWithRelType.from' => 'PaginationToken', 'getRelatingEventsWithRelType.to' => 'PaginationToken',
  'getRelatingEventsWithRelTypeAndEventType.from' => 'PaginationToken',
  'getRelatingEventsWithRelTypeAndEventType.to' => 'PaginationToken',
  'getKeysChanges.from' => 'SyncToken', 'getKeysChanges.to' => 'SyncToken',
  'getThreadRoots.from' => 'PaginationToken', 'getSpaceHierarchy.from' => 'PaginationToken'
}.freeze

# Swift type of a path or query parameter whose schema is a plain string, by name.
PARAMETER_NAME_TYPES = {
  'txnId' => 'TransactionId', 'eventType' => 'EventType', 'stateKey' => 'StateKey', 'deviceId' => 'DeviceId',
  'filterId' => 'FilterID', 'roomIdOrAlias' => 'RoomOrAlias', 'userId' => 'UserId', 'roomId' => 'RoomId',
  'eventId' => 'EventId', 'roomAlias' => 'RoomAlias', 'serverName' => 'ServerName',
  'version' => 'BackupVersionID'
}.freeze

# Swift type of a string property of a body or response model, by JSON key, when the schema gives no format.
KEY_TYPES = {
  'device_id' => 'DeviceId', 'user_id' => 'UserId', 'room_id' => 'RoomId', 'event_id' => 'EventId',
  'txn_id' => 'TransactionId'
}.freeze

# Swift type of a property by `Model.json_key`, where the schema says plain string but the value is a typed
# open set or identifier.
PROPERTY_TYPES = {
  'LoginRequest.type' => 'LoginFlowType',
  'PostRoomKeysVersionResponse.version' => 'BackupVersionID',
  'GetRoomKeysVersionCurrentResponse.version' => 'BackupVersionID',
  'GetRoomKeysVersionResponse.version' => 'BackupVersionID',
  'IdentityRegisterAccountResponse.token' => 'IdentityAccessToken'
}.freeze

# Secret-bearing properties: the wrapper that keeps them out of logs (BB 7.3), by JSON key. `id_access_token` is
# the identity server's token that a homeserver request carries for the identity server (bind, invites).
SECRET_KEYS = {
  'access_token' => 'AccessToken', 'refresh_token' => 'RefreshToken', 'password' => 'Passphrase',
  'new_password' => 'Passphrase', 'id_access_token' => 'IdentityAccessToken'
}.freeze

# Shared definition files whose schema is a hand-written type, by file stem.
DEFINITION_TYPES = {
  'client_event' => 'ReceivedEvent',
  'auth_data' => 'UIAAuthData',
  'user_identifier' => 'UserIdentifier'
}.freeze

# Operations whose response is a hand-written type.
RESPONSE_TYPES = {
  'sync' => { type: 'RawResponseBody', decode: 'RawResponseBody(body: response.body)', round_trip: false },
  'getVersions' => { type: 'SupportedVersions' },
  'getCapabilities' => { type: 'ServerCapabilities' },
  'getConfig' => { type: 'MediaConfig' },
  'getConfigAuthed' => { type: 'MediaConfig' },
  'getAuthMetadata' => { type: 'AuthServerMetadata' },
  'getLoginFlows' => { type: 'LoginFlows' },
  'getWellknown' => { type: 'ClientWellKnown' }
}.freeze

# Operations that answer bytes: the response is the media content, read from the headers.
BINARY_RESPONSES = %w[
  getContent getContentOverrideName getContentThumbnail getContentAuthed getContentOverrideNameAuthed
  getContentThumbnailAuthed
].freeze

# The four OAuth server endpoints are not Client-Server operations. They are hand-written in
# Sources/FabricAPI/Auth/OAuthEndpoints.swift and listed here so `OperationID` and the manifest have them.
OAUTH_OPERATIONS = [
  { id: 'oauthRegister', method: 'POST', doc: 'Dynamic client registration at the authorisation server.',
    effect: 'nonIdempotentWrite', body: 'json' },
  { id: 'oauthToken', method: 'POST', doc: 'Token endpoint: code exchange, refresh and device grants.',
    effect: 'nonIdempotentWrite', body: 'form' },
  { id: 'oauthRevoke', method: 'POST', doc: 'Token revocation endpoint.', effect: 'idempotentWrite',
    body: 'form' },
  { id: 'oauthDeviceAuthorization', method: 'POST', doc: 'Device authorisation endpoint.',
    effect: 'nonIdempotentWrite', body: 'form' }
].freeze

# The `submit_url` of a third-party validation (`RequestTokenResponse.submitUrl`) is not a Client-Server path either:
# the homeserver names an absolute address that takes the Identity Service API's `POST /validate/*/submitToken`
# body. It is hand-written in Sources/FabricAPI/Auth/ValidationTokenSubmission.swift and listed here so
# `OperationID` and the manifest have it.
VALIDATION_OPERATIONS = [
  { id: 'submitValidationToken', method: 'POST', doc: 'Third-party validation token at a `submit_url`.',
    effect: 'idempotentWrite', body: 'json' }
].freeze

# Every operation that goes to an absolute address instead of a Client-Server path.
ABSOLUTE_OPERATIONS = (OAUTH_OPERATIONS + VALIDATION_OPERATIONS).freeze

# Operations whose resident servers travel as `via` from v1.12 and as `server_name` before it (CR-W14-24, N05):
# joining.yaml and knocking.yaml add `via` in v1.12, the v1.12 changelog deprecates `server_name` (MSC4156) and the
# v1.14 changelog removes it (MSC4213), so the v1.19 files name only `via`, yet a server advertising nothing from
# v1.12 knows only `server_name`. The spec's `via` parameter becomes one stored `servers: JoinRouting?`, a
# hand-written FabricAPI type that renders exactly one of the two names, so a request can never carry both.
JOIN_ROUTING = { 'joinRoom' => 'via', 'knockRoom' => 'via' }.freeze

# Query parameter names whose integer value is a server-side wait in milliseconds, modelled as `Duration`.
DURATION_QUERY = { 'timeout' => 'serverTimeout', 'timeout_ms' => 'serverTimeout' }.freeze

# Swift names a stored property may not take: the endpoint's own members, or a model's.
RESERVED_PROPERTY_NAMES = %w[
  path query body method auth effect rateClass operation timeout decode location pathTemplate profile Response
  base self Type init description hashValue extensions jsonValue
].to_set.freeze

# Swift names a model's stored property may not take.
MODEL_RESERVED_NAMES = %w[self Type init hashValue extensions jsonValue modelledKeys].to_set.freeze

SWIFT_KEYWORDS = %w[
  associatedtype class deinit enum extension fileprivate func import init inout internal let open operator
  private precedencegroup protocol public rethrows static struct subscript typealias var break case catch
  continue default defer do else fallthrough for guard if in repeat return throw switch where while Any as
  await false is nil self Self super throws true try package some any
].to_set.freeze

# Names the generator gives shared definitions when the file name would clash with a hand-written type or a
# Swift keyword.
SHARED_RENAMES = {
  'Protocol' => 'ThirdPartyProtocol', 'Tag' => 'RoomTagEntry', 'PushRule' => 'PushRuleEntry',
  'PushRuleset' => 'PushRulesetEntry', 'PushCondition' => 'PushConditionEntry',
  'OpenidToken' => 'OpenIdTokenResponse', 'RoomSummary' => 'RoomSummaryEntry',
  'DeviceKeys' => 'DeviceKeysEntry', 'CrossSigningKey' => 'CrossSigningKeyEntry',
  'OneTimeKeys' => 'OneTimeKeysEntry', 'EncryptedFile' => 'EncryptedFileEntry',
  'User' => 'ThirdPartyUser', 'Location' => 'ThirdPartyLocation', 'Homeserver' => 'WellKnownHomeserver',
  'IdentityServer' => 'WellKnownIdentityServer'
}.freeze

# Integer members that are counts (`WireNumber.count`): every other integer member is only kept within canonical
# JSON's range (`WireNumber.integer`, lint L48).
WIRE_COUNT_KEY = /(\A|_)count\z|\Anum_|_count_estimate\z|\Acount\z/.freeze

# Properties the specification requires but its own examples (or servers) leave out; decoded as optional so
# one missing member never fails a whole response. Keyed by the model name then the JSON key.
OPTIONAL_OVERRIDES = {
  'ThirdPartyProtocol' => %w[icon]
}.freeze

# Swift types that conform to `ByteIdentified`, so their text is `rawValue`.
IDENTIFIER_TYPES = %w[
  RoomId UserId EventId RoomAlias ServerName MxcUri DeviceId TransactionId EventType StateKey FilterID
  SyncToken PaginationToken RoomOrAlias BackupVersionID
].to_set.freeze

DOC_WIDTH = 110

# The HTTP APIs the generator reads. Client-Server keeps the spec's names; the Identity Service API (whose
# `getVersions` and `logout` clash with Client-Server operations) is prefixed, so both live in one
# `OperationID` and one module.
SpecAPI = Struct.new(:name, :dir, :type_prefix, :case_prefix, :raw_prefix, :folder_prefix, keyword_init: true)
CLIENT_SERVER_API = SpecAPI.new(
  name: 'client-server', dir: 'data/api/client-server', type_prefix: '', case_prefix: '', raw_prefix: '', folder_prefix: ''
)
IDENTITY_API = SpecAPI.new(
  name: 'identity', dir: 'data/api/identity', type_prefix: 'Identity', case_prefix: 'identity', raw_prefix: 'identity.',
  folder_prefix: 'Identity'
)
SPEC_APIS = [CLIENT_SERVER_API, IDENTITY_API].freeze

# ---------------------------------------------------------------------------------------------------------
# Naming and documentation helpers.
# ---------------------------------------------------------------------------------------------------------

def words_of(text)
  text.to_s.split(/[^A-Za-z0-9]+/).reject(&:empty?)
end

# `event_id` -> `eventId`, `m.login.password` -> `mLoginPassword`, `M_FORBIDDEN` -> `mForbidden`.
def lower_camel(text)
  words = words_of(text)
  return 'value' if words.empty?

  head = words.first
  head = head == head.upcase ? head.downcase : head[0].downcase + head[1..]
  name = head + words.drop(1).map { |w| w == w.upcase ? w[0] + w[1..].downcase : w[0].upcase + w[1..] }.join
  name.match?(/\A[0-9]/) ? "value#{name[0].upcase}#{name[1..]}" : name
end

def upper_camel(text)
  name = words_of(text).map { |w| w[0].upcase + w[1..] }.join
  name = "Value#{name}" if name.match?(/\A[0-9]/)
  name.empty? ? 'Value' : name
end

def esc(name)
  SWIFT_KEYWORDS.include?(name) ? "`#{name}`" : name
end

def swift_string(text)
  "\"#{text.to_s.gsub('\\') { '\\\\' }.gsub('"') { '\\"' }}\""
end

# A block of `///` lines wrapped at DOC_WIDTH.
def doc_lines(text, indent = '')
  clean = sanitize_doc(text)
  clean = 'Defined by the specification.' if clean.empty?
  width = DOC_WIDTH - indent.length - 4
  lines = []
  current = +''
  clean.split(/\s+/).each do |word|
    if current.empty?
      current = word.dup
    elsif current.length + 1 + word.length <= width
      current << ' ' << word
    else
      lines << "#{indent}/// #{current}"
      current = word.dup
    end
  end
  lines << "#{indent}/// #{current}" unless current.empty?
  lines.join("\n")
end

# The first paragraph of a spec description without Hugo shortcodes and markdown, capped.
def sanitize_doc(text, limit = 360)
  return '' if text.nil?

  paragraphs = text.to_s.split(/\n\s*\n/).map do |paragraph|
    paragraph.lines.reject { |l| l =~ /\{\{[%<]/ || l =~ /\A\s*```/ }.join.gsub(/\s+/, ' ').strip
  end.reject(&:empty?)
  first = paragraphs.first.to_s.gsub(/\[([^\]]*)\]\([^)]*\)/, '\1').delete('`\\')
  return first if first.length <= limit

  cut = first[0, limit]
  sentence = cut.rindex(/[.!?](\s|\z)/)
  return cut[0..sentence] if sentence && sentence > limit / 3

  cut = cut[0, cut.rindex(/\s/) || limit]
  "#{cut.sub(/[,;:.]\z/, '')}..."
end

# ---------------------------------------------------------------------------------------------------------
# Spec loading: OpenAPI files with `$ref` resolution across files.
# ---------------------------------------------------------------------------------------------------------

class SpecLoader
  attr_reader :api_dir, :spec_dir

  def initialize(spec_dir)
    @spec_dir = spec_dir
    @api_dir = File.join(spec_dir, CLIENT_SERVER_API.dir)
    @cache = {}
  end

  def document(path)
    @cache[path] ||= YAML.load_file(path)
  end

  # Follows `$ref` chains. Returns the target node, the file it lives in and the canonical id of the last
  # reference hop (nil when the node was not reached through a reference).
  def deref(node, file)
    ref_id = nil
    hops = 0
    while node.is_a?(Hash) && node['$ref']
      hops += 1
      raise "reference loop at #{node['$ref']}" if hops > 20

      target, fragment = node['$ref'].split('#', 2)
      path = target.empty? ? file : File.expand_path(target, File.dirname(file))
      current = document(path)
      (fragment || '').split('/').reject(&:empty?).each { |key| current = current[key.gsub('~1', '/').gsub('~0', '~')] }
      ref_id = "#{path}##{fragment}"
      node = current
      file = path
    end
    [node, file, ref_id]
  end

  def operation_files(api = CLIENT_SERVER_API)
    Dir[File.join(@spec_dir, api.dir, '*.yaml')].sort
  end
end

# ---------------------------------------------------------------------------------------------------------
# The operation model.
# ---------------------------------------------------------------------------------------------------------

# `id` is the `OperationID` raw value (the spec's `operationId`, prefixed for the identity API) and keys every
# table above; `spec_id` is the `operationId` as the spec spells it.
Operation = Struct.new(
  :id, :spec_id, :api, :type_name, :case_name, :file_stem, :file, :method, :base, :segments, :template, :summary,
  :description, :deprecated, :added_in, :auth, :effect, :rate, :timeout, :parameters, :raw,
  keyword_init: true
)
Parameter = Struct.new(:name, :location, :required, :schema, :file, :description, keyword_init: true)

BASES = [
  ['/_matrix/client/v3', 'clientV3'], ['/_matrix/client/v1', 'clientV1'], ['/_matrix/media/v3', 'mediaV3'],
  ['/_matrix/media/v1', 'mediaV1'], ['/.well-known/matrix', 'wellKnown'], ['/_matrix/client', 'clientUnversioned'],
  ['/_matrix/identity/v2', 'identityV2'], ['/_matrix/identity', 'identityUnversioned']
].freeze

BASE_PREFIXES = {
  'clientV3' => '/_matrix/client/v3', 'clientV1' => '/_matrix/client/v1', 'mediaV3' => '/_matrix/media/v3',
  'mediaV1' => '/_matrix/media/v1', 'wellKnown' => '/.well-known/matrix', 'clientUnversioned' => '/_matrix/client',
  'identityV2' => '/_matrix/identity/v2', 'identityUnversioned' => '/_matrix/identity'
}.freeze

class OperationReader
  def initialize(loader, api = CLIENT_SERVER_API)
    @loader = loader
    @api = api
  end

  def read_all
    @loader.operation_files(@api).flat_map { |file| read_file(file) }
  end

  private

  def read_file(file)
    doc = @loader.document(file)
    base_path = doc['servers'].first['variables']['basePath']['default']
    stem = File.basename(file, '.yaml')
    (doc['paths'] || {}).flat_map do |path, methods|
      methods.filter_map do |method, raw|
        next unless %w[get put post delete].include?(method)

        build(stem, file, base_path, path.strip, method.upcase, raw)
      end
    end
  end

  def build(stem, file, base_path, path, method, raw)
    full = base_path + path
    prefix, base = BASES.find { |p, _| full == p || full.start_with?("#{p}/") }
    raise "no base for #{full}" unless prefix

    remainder = full[prefix.length..]
    spec_id = raw['operationId']
    id = @api.raw_prefix + spec_id
    case_name = @api.case_prefix.empty? ? lower_camel(spec_id) : @api.case_prefix + upper_camel(spec_id)
    op = Operation.new(
      id: id, spec_id: spec_id, api: @api, type_name: @api.type_prefix + upper_camel(spec_id), case_name: case_name,
      file_stem: stem, file: file, method: method,
      base: base, segments: segments_of(remainder, full), template: remainder, summary: raw['summary'],
      description: raw['description'], deprecated: raw['deprecated'] ? true : false,
      added_in: raw['x-addedInMatrixVersion'], raw: raw
    )
    op.auth = auth_of(id, raw['security'])
    op.effect = effect_of(id, method)
    file_key = @api == CLIENT_SERVER_API ? stem : "#{@api.name}/#{stem}"
    op.rate = RATE_BY_OPERATION[id] || RATE_BY_FILE[file_key] || (op.effect == 'read' ? 'fetch' : 'send')
    op.timeout = TIMEOUT_BY_OPERATION[id] || '.standard'
    op.parameters = (raw['parameters'] || []).map { |p| read_parameter(p, file) }
    op
  end

  def segments_of(remainder, full)
    remainder.split('/', -1).drop(1).map do |segment|
      if segment =~ /\A\{([A-Za-z0-9_]+)\}\z/
        [:parameter, Regexp.last_match(1)]
      else
        raise "mixed segment #{segment} in #{full}" if segment.include?('{')

        [:literal, segment]
      end
    end
  end

  def read_parameter(node, file)
    resolved, defined_in, = @loader.deref(node, file)
    Parameter.new(
      name: resolved['name'], location: resolved['in'], required: resolved['required'] ? true : false,
      schema: resolved['schema'] || {}, file: defined_in, description: resolved['description']
    )
  end

  # An identity operation that accepts a token requires the identity server's own token (identity-service-api.md
  # "Authentication": its tokens "cannot be used to authenticate Client-Server API requests", and the other way
  # round), which the coordinator takes only from an identity-server scope.
  def auth_of(id, security)
    return AUTH_OVERRIDES[id] if AUTH_OVERRIDES.key?(id)

    entries = security || []
    token = entries.any? { |entry| !entry.empty? }
    return (token ? 'identityToken' : 'none') if @api == IDENTITY_API
    return 'optionalToken' if token && entries.any?(&:empty?)

    token ? 'accessToken' : 'none'
  end

  def effect_of(id, method)
    return 'nonIdempotentWrite' if NON_IDEMPOTENT.include?(id)
    return 'read' if method == 'GET' || POST_QUERIES.include?(id)

    'idempotentWrite'
  end
end

# ---------------------------------------------------------------------------------------------------------
# Schema to Swift type resolution.
# ---------------------------------------------------------------------------------------------------------

# A resolved Swift type: `kind` is :prim, :array or :map; `spelling` is the Swift text.
SwiftType = Struct.new(:kind, :spelling, :elem, keyword_init: true)
Property = Struct.new(:json_key, :name, :type, :required, :doc, keyword_init: true)
Model = Struct.new(:name, :doc, :properties, :owner, keyword_init: true)
EnumDecl = Struct.new(:name, :doc, :values, :owner, keyword_init: true)

class TypeResolver
  attr_reader :models, :enums
  attr_accessor :owner

  def initialize(loader)
    @loader = loader
    @models = {}
    @enums = {}
    @ref_names = {}
    @used_names = Set.new
    @building = Set.new
    @owner = nil
  end

  def prim(spelling)
    SwiftType.new(kind: :prim, spelling: spelling)
  end

  # Reserves `name` (or the first free `name2`, `name3`, ...) so no two generated types share a name.
  def unique_name(name)
    candidate = name
    counter = 2
    while @used_names.include?(candidate)
      candidate = "#{name}#{counter}"
      counter += 1
    end
    @used_names << candidate
    candidate
  end

  # Resolves `schema` (living in `file`) to a Swift type. `hint` names generated models and enums; `key` is
  # the JSON key or parameter name used for identifier and secret hints.
  def resolve(schema, file, hint:, key: nil, depth: 0)
    node, defined_in, ref = @loader.deref(schema, file)
    return prim('JSONValue') if !node.is_a?(Hash) || depth > 10

    if ref
      override = definition_override(ref)
      return prim(override) if override
      return prim('JSONValue') if ref.include?('/event-schemas/')
    end
    flat = flatten(node, defined_in)
    return prim('JSONValue') if flat[:event_schema]

    return prim('ReceivedEvent') if event_shaped?(flat)

    shaped = known_shape(flat)
    return prim(shaped) if shaped

    shared = ref ? shared_name_for(ref) : nil
    resolve_flat(flat, shared || hint, key: key, depth: depth, shared: !shared.nil?)
  end

  private

  # Objects the protocol layer already models: the spec inlines the same schema in several operations, so the
  # shape decides, and consumers get one typed value (EI 1.4) instead of one anonymous struct per operation.
  def known_shape(flat)
    keys = flat[:props].keys
    return 'UIAAuthData' if keys.include?('session') && keys.include?('type') && keys.length <= 3
    return 'DeviceKeysObject' if %w[user_id device_id algorithms keys signatures].all? { |k| keys.include?(k) }
    return 'CrossSigningKeyObject' if %w[user_id usage keys].all? { |k| keys.include?(k) } && keys.length <= 4

    nil
  end

  # A room event object (type, sender, content and an event ID): decoded leniently by `ReceivedEvent`, so a
  # response never fails because one event of it is malformed (C47).
  def event_shaped?(flat)
    %w[type sender content event_id].all? { |key| flat[:props].key?(key) }
  end

  def definition_override(ref)
    path, fragment = ref.split('#', 2)
    return unless path.include?('/definitions/') && fragment.to_s.empty?

    DEFINITION_TYPES[File.basename(path, '.yaml')]
  end

  def shared_name_for(ref)
    return @ref_names[ref] if @ref_names.key?(ref)

    path, fragment = ref.split('#', 2)
    stem = File.basename(path, '.yaml')
    name =
      if fragment.to_s.empty?
        upper_camel(stem)
      elsif fragment.start_with?('/components/schemas/')
        upper_camel(stem) + upper_camel(fragment.split('/').last)
      end
    return nil unless name

    # The identity API's definitions share file names with Client-Server ones (`request_email_validation`).
    name = IDENTITY_API.type_prefix + name if path.include?("/#{IDENTITY_API.dir}/")
    @ref_names[ref] = unique_name(SHARED_RENAMES.fetch(name, name))
  end

  # Merges `allOf` members into one description of an object schema.
  def flatten(node, file)
    flat = {
      props: {}, required: [], additional: node['additionalProperties'], pattern: node['patternProperties'],
      type: node['type'], description: node['description'], enum: node['enum'], items: node['items'],
      format: node['format'], one_of: node['oneOf'] || node['anyOf'], file: file, event_schema: false
    }
    (node['allOf'] || []).each do |member|
      sub, sub_file, sub_ref = @loader.deref(member, file)
      if sub_ref&.include?('/event-schemas/')
        flat[:event_schema] = true
        next
      end
      merge_part(flat, flatten(sub, sub_file))
    end
    (node['properties'] || {}).each { |k, v| flat[:props][k] = [v, file] }
    flat[:required] |= (node['required'] || [])
    flat
  end

  def merge_part(flat, part)
    flat[:event_schema] ||= part[:event_schema]
    flat[:props].merge!(part[:props])
    flat[:required] |= part[:required]
    %i[additional pattern type description enum items format one_of].each { |k| flat[k] = part[k] if flat[k].nil? }
  end

  def resolve_flat(flat, name, key:, depth:, shared:)
    type = normalise_type(flat[:type])
    if flat[:enum].is_a?(Array) && type == 'string' && flat[:enum].all?(String)
      return enum_type(flat, name, shared: shared)
    end
    return prim('JSONValue') if flat[:one_of] && flat[:props].empty?

    case type
    when 'string' then string_type(flat, key)
    when 'integer' then prim('Int64')
    when 'boolean' then prim('Bool')
    when 'array' then array_type(flat, name, key: key, depth: depth)
    when 'object', nil then object_type(flat, name, type, depth: depth, shared: shared)
    else prim('JSONValue')
    end
  end

  # Whether a schema admits `null` next to another type.
  def nullable?(schema)
    schema['type'].is_a?(Array) && schema['type'].include?('null')
  end

  def normalise_type(type)
    return type unless type.is_a?(Array)

    rest = type - ['null']
    rest.length == 1 ? rest.first : 'mixed'
  end

  def string_type(flat, key)
    case flat[:format]
    when 'mx-room-id' then prim('RoomId')
    when 'mx-user-id' then prim('UserId')
    when 'mx-event-id' then prim('EventId')
    when 'mx-room-alias' then prim('RoomAlias')
    when 'mx-server-name' then prim('ServerName')
    when 'mx-mxc-uri' then prim('MxcUri')
    else prim(SECRET_KEYS[key.to_s] || KEY_TYPES[key.to_s] || 'String')
    end
  end

  def array_type(flat, name, key:, depth:)
    items = flat[:items]
    elem =
      if !items.is_a?(Hash) || nullable?(items)
        prim('JSONValue')
      else
        resolve(items, flat[:file], hint: name, key: key, depth: depth + 1)
      end
    elem = prim('PushAction') if key.to_s == 'actions' && elem.spelling == 'JSONValue'
    SwiftType.new(kind: :array, spelling: "[#{elem.spelling}]", elem: elem)
  end

  def object_type(flat, name, type, depth:, shared:)
    return map_or_object(flat, name, depth, type) if flat[:props].empty?
    return prim(name) if shared && (@models.key?(name) || @building.include?(name))

    final = shared ? name : unique_name(name)
    @building << final
    props = flat[:props].map { |json_key, (schema, schema_file)| build_property(json_key, schema, schema_file, flat, final, depth) }
    @building.delete(final)
    @models[final] = Model.new(name: final, doc: flat[:description], properties: dedupe(props), owner: shared ? nil : @owner)
    prim(final)
  end

  def map_or_object(flat, name, depth, type)
    value_schema = (flat[:pattern] || {}).values.first
    value_schema = flat[:additional] if value_schema.nil? && flat[:additional].is_a?(Hash)
    return prim(type.nil? ? 'JSONValue' : 'JSONObject') if value_schema.nil?

    elem = resolve(value_schema, flat[:file], hint: "#{name}Value", depth: depth + 1)
    SwiftType.new(kind: :map, spelling: "JSONMap<#{elem.spelling}>", elem: elem)
  end

  def build_property(json_key, schema, schema_file, flat, parent, depth)
    type = resolve(schema, schema_file, hint: parent + upper_camel(json_key), key: json_key, depth: depth + 1)
    forced = PROPERTY_TYPES["#{parent}.#{json_key}"]
    type = prim(forced) if forced
    node, = @loader.deref(schema, schema_file)
    describe_nested(type, json_key, parent)
    Property.new(
      json_key: json_key, name: property_name(json_key), type: type,
      required: flat[:required].include?(json_key) && !OPTIONAL_OVERRIDES.fetch(parent, []).include?(json_key),
      doc: node.is_a?(Hash) ? node['description'] : nil
    )
  end

  public

  # Gives a generated model that has no description of its own one, so every declaration says what it is.
  def describe(name, text)
    model = @models[name]
    model.doc = text if model && model.doc.nil?
  end

  private

  # Documents a nested model by where it sits: the property of its parent, or an element of that property.
  def describe_nested(type, json_key, parent)
    inner = type.kind == :array ? type.elem : type
    return unless inner.kind == :prim

    text = type.kind == :array ? "An element of the `#{json_key}` list of `#{parent}`." : "The `#{json_key}` object of `#{parent}`."
    describe(inner.spelling, text)
  end

  def property_name(json_key)
    name = lower_camel(json_key)
    MODEL_RESERVED_NAMES.include?(name) ? "#{name}Value" : name
  end

  def dedupe(props)
    seen = Hash.new(0)
    props.map do |prop|
      seen[prop.name] += 1
      prop.name = "#{prop.name}#{seen[prop.name]}" if seen[prop.name] > 1
      prop
    end
  end

  def enum_type(flat, name, shared:)
    return prim(name) if shared && @enums.key?(name)

    final = shared ? name : unique_name(name)
    @enums[final] = EnumDecl.new(name: final, doc: flat[:description], values: flat[:enum], owner: shared ? nil : @owner)
    prim(final)
  end
end

# ---------------------------------------------------------------------------------------------------------
# What each operation needs: stored properties, body, response.
# ---------------------------------------------------------------------------------------------------------

# One stored property of an endpoint: a path, query or body parameter, or the timeout profile.
Stored = Struct.new(
  :name, :json_key, :kind, :type, :required, :doc, :default, :text_name, keyword_init: true
)
OperationPlan = Struct.new(
  :operation, :stored, :body, :response, :request_codec, :response_codec, :example_response_status,
  keyword_init: true
)
BodyPlan = Struct.new(:kind, :property, keyword_init: true)
ResponsePlan = Struct.new(:kind, :type, :status, :decode, :round_trip, keyword_init: true)

class Planner
  def initialize(loader, resolver)
    @loader = loader
    @resolver = resolver
  end

  def plan(op)
    @resolver.owner = op.id
    stored = op.parameters.reject { |p| p.location == 'header' }.map { |p| stored_of(op, p) }
    body = body_of(op)
    stored << body.property if body.property
    profile = PROFILE_PARAMETER[op.id]
    if profile
      stored << Stored.new(
        name: 'profile', kind: :profile, type: SwiftType.new(kind: :prim, spelling: 'TimeoutProfile'),
        required: profile[:default].nil?, doc: 'How long the request may wait for bytes; chosen by the caller.',
        default: profile[:default]
      )
    end
    OperationPlan.new(operation: op, stored: order(stored), body: body, response: response_of(op))
  end

  private

  def order(stored)
    path = stored.select { |s| s.kind == :path }
    query = stored.select { |s| s.kind == :query }
    rest = stored.reject { |s| %i[path query].include?(s.kind) }
    required_first = ->(list) { list.each_with_index.sort_by { |s, i| [s.required ? 0 : 1, i] }.map(&:first) }
    path + required_first.call(query) + required_first.call(rest)
  end

  def stored_of(op, param)
    return routing_of(param) if JOIN_ROUTING[op.id] == param.name && param.location == 'query'

    kind = param.location == 'path' ? :path : :query
    type, name = parameter_type(op, param)
    Stored.new(
      name: name, json_key: param.name, kind: kind, type: type, required: kind == :path || param.required,
      doc: param.description || "The `#{param.name}` #{kind} parameter."
    )
  end

  # The `servers` property that replaces the spec's `via` parameter of a JOIN_ROUTING operation.
  def routing_of(param)
    Stored.new(
      name: 'servers', json_key: param.name, kind: :query, type: SwiftType.new(kind: :routing, spelling: 'JoinRouting'),
      required: false,
      doc: 'The servers to attempt the request through, one of which must be participating in the room, under the ' \
           'one parameter name the server reads (JoinRouting).'
    )
  end

  def parameter_type(op, param)
    schema, = @loader.deref(param.schema, param.file)
    plain_string = [nil, 'string'].include?(schema['type']) && !schema['enum'] && !schema['format'] &&
                   !schema['properties']
    name = lower_camel(param.name)
    name = "#{name}Parameter" if RESERVED_PROPERTY_NAMES.include?(name)
    if schema['type'] == 'integer' && param.location == 'query' && DURATION_QUERY.key?(param.name)
      return [SwiftType.new(kind: :prim, spelling: 'Duration'), DURATION_QUERY[param.name]]
    end
    if plain_string
      override = PARAMETER_TYPES["#{op.id}.#{param.name}"] || PARAMETER_NAME_TYPES[param.name]
      return [SwiftType.new(kind: :prim, spelling: override), name] if override
    end
    type = @resolver.resolve(param.schema, param.file, hint: op.type_name + upper_camel(param.name), key: param.name)
    [type, name]
  end

  def body_of(op)
    request = op.raw['requestBody']
    return bodyless_plan(op) unless request

    node, file, = @loader.deref(request, op.file)
    required = node['required'] ? true : false
    content = node['content'] || {}
    if content.key?('application/json')
      json_body(op, content['application/json'], file, required)
    elsif content.key?('application/octet-stream') || !content.empty?
      property = Stored.new(
        name: 'file', kind: :body, type: SwiftType.new(kind: :prim, spelling: 'StagedFile'), required: true,
        doc: 'The staged file streamed as the request body with a known `Content-Length`.'
      )
      BodyPlan.new(kind: :file, property: property)
    else
      bodyless_plan(op)
    end
  end

  # The body of an operation whose spec gives no `requestBody`: the empty JSON object for a POST or PUT
  # (BODYLESS_WRITES), nothing otherwise.
  def bodyless_plan(op)
    required = EmptyObjectBody.required?(api: op.api.name, method: op.method, operation_id: op.spec_id)
    BodyPlan.new(kind: required ? :empty_object : :none)
  end

  def json_body(op, media, file, required)
    schema = media['schema'] || {}
    type = @resolver.resolve(schema, file, hint: "#{op.type_name}Request", key: nil)
    model = type.kind == :prim && @resolver.models.key?(type.spelling)
    @resolver.describe(type.spelling, "The JSON request body of `#{op.spec_id}`.")
    name = model ? 'request' : 'content'
    all_optional = model && @resolver.models[type.spelling].properties.none?(&:required)
    property = Stored.new(
      name: name, json_key: nil, kind: :body, type: type, required: required,
      doc: model ? 'The JSON request body.' : 'The JSON request body, kept as the caller built it.',
      default: required && all_optional ? "#{type.spelling}()" : nil
    )
    BodyPlan.new(kind: :json, property: property)
  end

  def response_of(op)
    override = RESPONSE_TYPES[op.id]
    if override
      return ResponsePlan.new(
        kind: :custom, type: SwiftType.new(kind: :prim, spelling: override[:type]), status: 200,
        decode: override[:decode], round_trip: override.fetch(:round_trip, true)
      )
    end
    if BINARY_RESPONSES.include?(op.id)
      return ResponsePlan.new(
        kind: :custom, type: SwiftType.new(kind: :prim, spelling: 'MediaContent'), status: 200,
        decode: 'MediaContent(response: response)', round_trip: false
      )
    end
    responses = op.raw['responses'] || {}
    code, node = responses.select { |c, _| c.to_s.start_with?('2') }.min_by { |c, _| c.to_s }
    return ResponsePlan.new(kind: :empty, type: SwiftType.new(kind: :prim, spelling: 'EmptyResponse'), status: 200) unless code

    resolved, file, = @loader.deref(node, op.file)
    media = (resolved['content'] || {})['application/json']
    unless media
      return ResponsePlan.new(kind: :empty, type: SwiftType.new(kind: :prim, spelling: 'EmptyResponse'), status: code.to_i)
    end

    type = @resolver.resolve(media['schema'] || {}, file, hint: "#{op.type_name}Response", key: nil)
    @resolver.describe(type.spelling, "The `#{code}` response of `#{op.spec_id}`.")
    ResponsePlan.new(kind: :json, type: type, status: code.to_i, round_trip: true)
  end
end

# ---------------------------------------------------------------------------------------------------------
# Swift emission.
# ---------------------------------------------------------------------------------------------------------

class SwiftEmitter
  def initialize(resolver)
    @resolver = resolver
  end

  # The text expression of `access` (a value of `type`) as it appears in a path or query string.
  def text_expression(type, access)
    spelling = type.spelling
    return "#{access}.rawValue" if IDENTIFIER_TYPES.include?(spelling)

    case spelling
    when 'String' then access
    when 'Int64' then "String(#{access})"
    when 'Bool' then "#{access} ? \"true\" : \"false\""
    when 'Duration' then "String(#{access}.wholeMilliseconds)"
    else
      @resolver.enums.key?(spelling) ? "#{access}.wireValue" : "String(describing: #{access})"
    end
  end

  CORE_TYPES = %w[
    RoomId UserId EventId RoomAlias ServerName MxcUri DeviceId TransactionId EventType StateKey FilterID SyncToken
    PaginationToken AccessToken RefreshToken Passphrase RoomVersionId ErrorCode UserText IdentityAccessToken
  ].freeze

  # The imports a generated file needs: declarations that mention a module's types need `package import`;
  # a module only reached for a method (`jsonValue()` of an open enum) needs an internal import.
  def imports(text)
    lines = []
    if CORE_TYPES.any? { |name| text.match?(/\b#{name}\b/) }
      lines << 'package import FabricCore'
    elsif text.match?(/\b(BackupVersionID|WireNumber)\b/)
      lines << 'import FabricCore'
    end
    json = /\bJSON(Codable|Object|Value|View|Key|DecodingError|Map)\b/
    # The empty body of an optional request body (`?? .object(JSONObject())`) is implementation only.
    if text.gsub('?? .object(JSONObject())', '').match?(json)
      lines << 'package import FabricJSON'
    elsif text.match?(json)
      lines << 'import FabricJSON'
    end
    if text.include?('OpenStringEnum') || text.match?(/\b(DeviceKeysObject|CrossSigningKeyObject|PushAction)\b/)
      lines << 'package import FabricProtocol'
    elsif text.match?(/\bLoginFlowType\b/) || @resolver.enums.keys.any? { |name| text.match?(/\b#{name}\b/) }
      lines << 'import FabricProtocol'
    end
    lines.join("\n")
  end

  # -- models ----------------------------------------------------------------------------------------------

  def model(model)
    props = model.properties
    out = []
    out << doc_lines(model.doc || "A JSON object defined by the specification (#{model.name}).")
    out << "package struct #{model.name}: JSONCodable, Equatable {"
    props.each do |prop|
      out << doc_lines(prop.doc || "The `#{prop.json_key}` member.", '    ')
      out << "    package let #{esc(prop.name)}: #{property_spelling(prop)}"
      out << ''
    end
    out << '    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.'
    out << '    package let extensions: JSONObject'
    out << ''
    out << model_init(props)
    out << ''
    out << model_decoder(props, model.name)
    out << ''
    out << model_encoder(props)
    out << ''
    out << '    /// The keys this model reads; every other member lands in `extensions`.'
    keys = props.map { |p| swift_string(p.json_key) }.join(', ')
    out << "    private static let modelledKeys: Set<JSONKey> = [#{keys}]"
    out << '}'
    out.join("\n")
  end

  def property_spelling(prop)
    prop.required ? prop.type.spelling : "#{prop.type.spelling}?"
  end

  def model_init(props)
    out = ['    /// Creates the value; optional members default to absent.']
    params = props.map do |prop|
      default = prop.required ? '' : ' = nil'
      "        #{esc(prop.name)}: #{property_spelling(prop)}#{default}"
    end
    params << '        extensions: JSONObject = JSONObject()'
    out << "    package init(\n#{params.join(",\n")}\n    ) {"
    props.each { |prop| out << "        self.#{esc(prop.name)} = #{esc(prop.name)}" }
    out << '        self.extensions = extensions'
    out << '    }'
    out.join("\n")
  end

  def model_decoder(props, model_name)
    out = ['    /// Decodes the object, keeping unmodelled members in `extensions`.']
    out << '    package init(json: JSONView) throws(JSONDecodingError) {'
    props.each do |prop|
      call = prop.required ? 'decode' : 'decodeOptional'
      read = "json.#{call}(#{prop.type.spelling}.self, at: #{swift_string(prop.json_key)})"
      bound = wire_number_bound(prop)
      out <<
        # Homeservers can retain a cleared avatar as an empty string. Keep validating non-empty MXCs.
        if model_name == 'GetUserProfileResponse' && prop.json_key == 'avatar_url' && !prop.required
          "        #{esc(prop.name)} = (try? json[\"avatar_url\"]?.string()) == \"\" ? nil : try #{read}"
        elsif bound.nil? then "        #{esc(prop.name)} = try #{read}"
        elsif prop.required then "        #{esc(prop.name)} = WireNumber.#{bound}(try #{read})"
        else "        #{esc(prop.name)} = try #{read}.map(WireNumber.#{bound})"
        end
    end
    out << '        extensions = try json.unmodelledMembers(except: Self.modelledKeys)'
    out << '    }'
    out.join("\n")
  end

  # The `WireNumber` range an integer member is brought into where it is decoded (lint L48): a count is never
  # negative nor above a billion, any other integer stays within canonical JSON's range. `nil` for other types.
  def wire_number_bound(prop)
    return nil unless prop.type.spelling == 'Int64'
    WIRE_COUNT_KEY.match?(prop.json_key.to_s) ? 'count' : 'integer'
  end

  def model_encoder(props)
    out = ['    /// Encodes the modelled members in specification order, then the extensions.']
    out << '    package func jsonValue() -> JSONValue {'
    out << '        JSONObject.assembled('
    out << '            ['
    props.each do |prop|
      key = swift_string(prop.json_key)
      name = esc(prop.name)
      out <<
        if prop.required
          "                JSONObject.Member(key: #{key}, value: #{name}.jsonValue()),"
        else
          "                #{name}.map { JSONObject.Member(key: #{key}, value: $0.jsonValue()) },"
        end
    end
    out << '            ], extensions: extensions)'
    out << '    }'
    out.join("\n")
  end

  # -- enums -----------------------------------------------------------------------------------------------

  def enum(decl)
    cases = case_names(decl.values)
    out = [doc_lines(decl.doc || "The values of the `#{decl.name}` field; other values are kept verbatim.")]
    out << "package enum #{decl.name}: OpenStringEnum {"
    decl.values.zip(cases).each do |value, name|
      out << "    /// `#{value}`."
      out << "    case #{esc(name)}"
    end
    out << '    /// A value this build does not know, kept verbatim.'
    out << '    case unknown(String)'
    out << ''
    out << '    /// Every case except `unknown`.'
    all = cases.map { |c| ".#{esc(c)}" }.join(', ')
    out << "    package static var knownCases: [#{decl.name}] { [#{all}] }"
    out << ''
    out << '    /// The wire value of the case.'
    out << '    package var wireValue: String {'
    out << '        switch self {'
    decl.values.zip(cases).each { |value, name| out << "        case .#{esc(name)}: #{swift_string(value)}" }
    out << '        case .unknown(let value): value'
    out << '        }'
    out << '    }'
    out << '}'
    out.join("\n")
  end

  def case_names(values)
    seen = Hash.new(0)
    values.map do |value|
      name = lower_camel(value)
      name = "#{name}Value" if %w[unknown knownCases wireValue].include?(name)
      seen[name] += 1
      seen[name] > 1 ? "#{name}#{seen[name]}" : name
    end
  end

  # -- endpoints -------------------------------------------------------------------------------------------

  def endpoint(plan)
    op = plan.operation
    out = []
    out << endpoint_doc(op)
    conformances = [op.api == IDENTITY_API ? 'IdentityServiceEndpoint' : 'SpecEndpoint']
    conformances << 'ReadEndpoint' if op.effect == 'read'
    out << "package struct #{op.type_name}: #{conformances.join(', ')}, Equatable {"
    out << endpoint_statics(plan)
    out << ''
    plan.stored.each do |stored|
      out << doc_lines(stored.doc, '    ')
      out << "    package let #{esc(stored.name)}: #{stored_spelling(stored)}"
      out << ''
    end
    out << endpoint_init(plan)
    out << ''
    out << endpoint_path(op)
    out << ''
    out << endpoint_query(plan)
    out << ''
    out << endpoint_body(plan)
    out << ''
    out << endpoint_timeout(plan)
    out << ''
    out << endpoint_decode(plan)
    out << '}'
    out.join("\n")
  end

  def endpoint_doc(op)
    summary = sanitize_doc(op.summary || op.id)
    full = "#{op.base_prefix}#{op.template}"
    lines = [doc_lines(summary), '///', "/// `#{op.method} #{full}`"]
    lines << '///' << "/// Added in Matrix v#{op.added_in}." if op.added_in
    lines << '///' << '/// Deprecated by the specification.' if op.deprecated
    lines.join("\n")
  end

  def stored_spelling(stored)
    stored.required || !stored.default.nil? ? stored.type.spelling : "#{stored.type.spelling}?"
  end

  def endpoint_statics(plan)
    op = plan.operation
    response = plan.response.type.spelling
    [
      '    /// The decoded success response.',
      "    package typealias Response = #{response}",
      '    /// The operation.',
      "    package static let operation = OperationID.#{esc(op.case_name)}",
      '    /// The HTTP method.',
      "    package static let method = HTTPMethod.#{op.method.downcase}",
      '    /// How the operation authenticates.',
      "    package static let auth = AuthRequirement.#{op.auth}",
      '    /// What repeating the request does on the server.',
      "    package static let effect = EffectClass.#{op.effect}",
      '    /// The coordinator pool the request belongs to.',
      "    package static let rateClass = RateClass.#{op.rate}",
      '    /// The prefix family of the path.',
      "    package static let base = APIBase.#{op.base}",
      '    /// The path template as the specification spells it, relative to the family prefix.',
      "    package static let pathTemplate = #{swift_string(op.template)}"
    ].join("\n")
  end

  def endpoint_init(plan)
    out = ['    /// Creates the request; a missing required parameter does not compile.']
    if plan.stored.empty?
      out << '    package init() {}'
      return out.join("\n")
    end
    params = plan.stored.map do |s|
      default = s.default ? " = #{s.default}" : (s.required ? '' : ' = nil')
      "        #{esc(s.name)}: #{stored_spelling(s)}#{default}"
    end
    out << "    package init(\n#{params.join(",\n")}\n    ) {"
    plan.stored.each { |s| out << "        self.#{esc(s.name)} = #{esc(s.name)}" }
    out << '    }'
    out.join("\n")
  end

  def endpoint_path(op)
    segments = op.segments.map do |kind, value|
      if kind == :literal
        ".literal(#{swift_string(value)})"
      else
        ".parameter(#{@path_texts.fetch(value)})"
      end
    end
    out = ['    /// The path built from the stored parameters, with parameters percent-encoded when rendered.']
    out << '    package var path: EndpointPath {'
    single = "        EndpointPath(base: Self.base, segments: [#{segments.join(', ')}])"
    if single.length <= 110
      out << single
    else
      out << "        EndpointPath(\n            base: Self.base,\n            segments: [\n#{segments.map { |x| "                #{x}," }.join("\n")}\n            ])"
    end
    out << '    }'
    out.join("\n")
  end

  # Registers how each path parameter becomes text before `endpoint_path` runs.
  def prepare_paths(plan)
    @path_texts = plan.stored.select { |s| s.kind == :path }.to_h do |s|
      [s.json_key, text_expression(s.type, esc(s.name))]
    end
  end

  def endpoint_query(plan)
    query = plan.stored.select { |s| s.kind == :query }
    out = ['    /// The query items, formatted without a locale.']
    out << '    package var query: [QueryItem] {'
    if query.empty?
      out << '        []'
    else
      scalars = query.reject { |s| %i[array map routing].include?(s.type.kind) }
      lists = query.select { |s| %i[array map routing].include?(s.type.kind) }
      out << "        #{scalar_items(scalars, lists.empty? ? '' : ' +')}"
      lists.each_with_index { |s, i| out << list_items(s, i == lists.length - 1) }
    end
    out << '    }'
    out.join("\n")
  end

  def scalar_items(scalars, trailing)
    return '[QueryItem]()' + trailing if scalars.empty?

    entries = scalars.map do |s|
      key = swift_string(s.json_key)
      name = esc(s.name)
      if s.required
        "            QueryItem(name: #{key}, value: #{text_expression(s.type, name)})"
      else
        "            #{name}.map { QueryItem(name: #{key}, value: #{text_expression(s.type, '$0')}) }"
      end
    end
    "([\n#{entries.join(",\n")}\n        ] as [QueryItem?]).compactMap(\\.self)#{trailing}"
  end

  # Array parameters repeat their name; object parameters are exploded into one item per member, sorted by
  # key so the same request always renders the same bytes.
  def list_items(stored, last)
    key = swift_string(stored.json_key)
    name = esc(stored.name)
    trailing = last ? '' : ' +'
    return "            (#{name}?.queryItems ?? [])#{trailing}" if stored.type.kind == :routing

    if stored.type.kind == :map
      source = stored.required ? "#{name}.entries" : "(#{name}?.entries ?? [:])"
      text = text_expression(stored.type.elem, '$0.value')
      return "            #{source}.sorted { $0.key < $1.key }.map { QueryItem(name: $0.key.rawValue, value: #{text}) }#{trailing}"
    end
    source = stored.required ? name : "(#{name} ?? [])"
    text = text_expression(stored.type.elem, '$0')
    "            #{source}.map { QueryItem(name: #{key}, value: #{text}) }#{trailing}"
  end

  def endpoint_body(plan)
    body = plan.body
    out = ['    /// The request body.', '    package var body: RequestBody {']
    out <<
      case body.kind
      when :none then '        .none'
      when :empty_object then '        .json(EncodedJSON(.object(JSONObject())))'
      when :file then '        .file(file)'
      else
        property = body.property
        name = esc(property.name)
        if property.required
          "        .json(EncodedJSON(#{name}.jsonValue()))"
        else
          "        .json(EncodedJSON(#{name}.map { $0.jsonValue() } ?? .object(JSONObject())))"
        end
      end
    out << '    }'
    out.join("\n")
  end

  def endpoint_timeout(plan)
    op = plan.operation
    out = ['    /// The first-byte and idle deadlines of the request.', '    package var timeout: TimeoutProfile {']
    out << (plan.stored.any? { |s| s.kind == :profile } ? '        profile' : "        #{op.timeout}")
    out << '    }'
    out.join("\n")
  end

  def endpoint_decode(plan)
    response = plan.response
    out = ['    /// Decodes the success response.']
    out << '    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {'
    out <<
      case response.kind
      when :empty then '        EmptyResponse()'
      when :custom
        response.decode ? "        #{response.decode}" : '        try ResponseDecoding.decode(Response.self, from: response)'
      else '        try ResponseDecoding.decode(Response.self, from: response)'
      end
    out << '    }'
    out.join("\n")
  end
end

Operation.class_eval do
  def base_prefix
    BASE_PREFIXES.fetch(base)
  end
end

# ---------------------------------------------------------------------------------------------------------
# Fixtures: manifest, error codes, examples.
# ---------------------------------------------------------------------------------------------------------

class Fixtures
  def initialize(loader, plans)
    @loader = loader
    @plans = plans
  end

  # The Client-Server operations and the OAuth endpoints under `operations`, as before; the Identity Service API's
  # under `identityOperations`, by the spec's own `operationId`.
  def manifest
    spec, identity = @plans.map(&:operation).partition { |op| op.api == CLIENT_SERVER_API }.map do |ops|
      ops.map do |op|
        {
          'operationId' => op.spec_id, 'file' => File.basename(op.file), 'method' => op.method, 'base' => op.base,
          'path' => op.template, 'effect' => op.effect, 'rateClass' => op.rate, 'auth' => op.auth,
          'specOperation' => true, 'deprecated' => op.deprecated
        }
      end
    end
    absolute = ABSOLUTE_OPERATIONS.map do |entry|
      {
        'operationId' => entry[:id], 'file' => nil, 'method' => entry[:method], 'base' => 'absolute',
        'path' => 'absolute', 'effect' => entry[:effect], 'rateClass' => 'authentication',
        'auth' => 'none', 'specOperation' => false, 'deprecated' => false
      }
    end
    JSON.pretty_generate('specVersion' => SPEC_VERSION, 'operations' => spec + absolute, 'identityOperations' => identity)
  end

  # Every `M_*` code the Client-Server specification mentions (prose and OpenAPI), minus the placeholder of
  # its error-format example; the codes only the Identity Service API names (its prose and OpenAPI), such as
  # `M_TERMS_NOT_SIGNED` and `M_INVALID_PEPPER`; `M_UNKNOWN_POS` (MSC4186) is not in the specification and is
  # added by the design.
  def error_codes
    root = @loader.spec_dir
    files = Dir[File.join(root, 'content/client-server-api/**/*.md')] + Dir[File.join(@loader.api_dir, '**/*.yaml')]
    codes = files.sort.flat_map { |f| File.read(f).scan(/M_[A-Z_]+/) }.uniq.sort - ['M_EXAMPLE_ERROR']
    identity_files = [File.join(root, 'content/identity-service-api.md')] + Dir[File.join(root, IDENTITY_API.dir, '**/*.yaml')]
    identity = identity_files.sort.flat_map { |f| File.read(f).scan(/M_[A-Z_]+/) }.uniq.sort - codes - ['M_EXAMPLE_ERROR']
    JSON.pretty_generate('specCodes' => codes, 'identityCodes' => identity, 'designCodes' => ['M_UNKNOWN_POS'])
  end

  def examples
    entries = @plans.flat_map { |plan| examples_of(plan.operation) }
    JSON.pretty_generate(entries)
  end

  private

  def examples_of(op)
    list = []
    request = op.raw['requestBody']
    if request
      node, file, = @loader.deref(request, op.file)
      media = (node['content'] || {})['application/json']
      collect(media, file).each { |name, value| list << entry(op, 'request', nil, name, value) } if media
    end
    (op.raw['responses'] || {}).each do |status, response|
      node, file, = @loader.deref(response, op.file)
      media = (node['content'] || {})['application/json']
      next unless media

      collect(media, file).each { |name, value| list << entry(op, 'response', status.to_i, name, value) }
    end
    list
  end

  def entry(op, kind, status, name, value)
    { 'operationId' => op.id, 'kind' => kind, 'status' => status, 'name' => name, 'value' => value }
  end

  # The examples of a media-type object: `example`, `examples` (OpenAPI named values) and the schema's own
  # `example` / `examples` after reference resolution.
  def collect(media, file)
    found = []
    found << ['example', media['example']] if media.key?('example')
    (media['examples'] || {}).each do |name, example|
      resolved, = @loader.deref(example, file)
      found << [name, resolved['value']] if resolved.is_a?(Hash) && resolved.key?('value')
    end
    schema, = @loader.deref(media['schema'] || {}, file)
    if schema.is_a?(Hash)
      found << ['schema.example', schema['example']] if schema.key?('example')
      (schema['examples'] || []).each_with_index { |value, i| found << ["schema.examples.#{i}", value] } if schema['examples'].is_a?(Array)
    end
    found.map { |name, value| [name, JSON.parse(JSON.generate(value))] }
  end
end

# ---------------------------------------------------------------------------------------------------------
# Generated Swift: operation identifiers, the catalogue, the error kind.
# ---------------------------------------------------------------------------------------------------------

class CatalogEmitter
  def initialize(plans, emitter, resolver)
    @plans = plans
    @emitter = emitter
    @resolver = resolver
  end

  def operation_id
    out = ['/// Every Client-Server operation of v1.19, every Identity Service API operation, the four OAuth server',
           '/// endpoints and the `submit_url` of a third-party validation; the raw value is the spec `operationId`,',
           '/// prefixed `identity.` for the Identity Service API (generated by `scripts/gen-endpoints.rb`).',
           'package enum OperationID: String, Sendable, Hashable, CaseIterable {']
    @plans.each do |plan|
      op = plan.operation
      out << "    /// `#{op.method} #{op.base_prefix}#{op.template}`."
      out << (op.case_name == op.id ? "    case #{esc(op.case_name)}" : "    case #{esc(op.case_name)} = #{swift_string(op.id)}")
    end
    ABSOLUTE_OPERATIONS.each do |entry|
      out << "    /// #{entry[:doc]}"
      out << "    case #{entry[:id]}"
    end
    out << ''
    out << '    /// Whether the operation is one of the specification (the OAuth endpoints and the `submit_url` are not).'
    out << '    package var isSpecOperation: Bool {'
    out << '        switch self {'
    out << "        case #{ABSOLUTE_OPERATIONS.map { |e| ".#{e[:id]}" }.join(', ')}: false"
    out << '        default: true'
    out << '        }'
    out << '    }'
    out << ''
    out << '    /// Whether the operation is one of the Identity Service API, sent only to an identity server.'
    out << '    package var isIdentityServiceOperation: Bool {'
    out << '        switch self {'
    identity = @plans.map(&:operation).select { |op| op.api == IDENTITY_API }
    out << "        case #{identity.map { |op| ".#{esc(op.case_name)}" }.join(', ')}: true"
    out << '        default: false'
    out << '        }'
    out << '    }'
    out << '}'
    "#{out.join("\n")}\n"
  end

  def catalog
    out = ["package import FabricJSON\nimport FabricProtocol\n"]
    out << '/// A function that decodes a spec example into the endpoint\'s model and encodes it again.'
    out << 'package typealias ExampleRoundTrip = @Sendable (JSONView) throws(JSONDecodingError) -> JSONValue'
    out << ''
    out << '/// How the models of one operation decode and re-encode the examples of the specification.'
    out << 'package struct ExampleCodec: Sendable {'
    out << '    /// The request body model, or `nil` when the operation has no JSON request body.'
    out << '    package let request: ExampleRoundTrip?'
    out << '    /// The success response model, or `nil` when its body is not decoded into a model.'
    out << '    package let response: ExampleRoundTrip?'
    out << ''
    out << '    /// A codec of the given round trips.'
    out << '    package init(request: ExampleRoundTrip?, response: ExampleRoundTrip?) {'
    out << '        self.request = request'
    out << '        self.response = response'
    out << '    }'
    out << '}'
    out << ''
    out << '/// Every generated endpoint type and the codecs of their models.'
    out << 'package enum EndpointCatalog {'
    out << '    /// The endpoint type of every Client-Server operation of the specification, in `OperationID` order.'
    out << '    package static let specEndpoints: [any SpecEndpoint.Type] = ['
    @plans.each { |plan| out << "        #{plan.operation.type_name}.self," if plan.operation.api == CLIENT_SERVER_API }
    out << '    ]'
    out << ''
    out << '    /// The endpoint type of every Identity Service API operation, in `OperationID` order.'
    out << '    package static let identityEndpoints: [any IdentityServiceEndpoint.Type] = ['
    @plans.each { |plan| out << "        #{plan.operation.type_name}.self," if plan.operation.api == IDENTITY_API }
    out << '    ]'
    out << ''
    out << '    /// The codec of the operation\'s models for the round trip of spec examples.'
    out << '    package static func exampleCodec(for operation: OperationID) -> ExampleCodec {'
    out << '        switch operation {'
    @plans.each { |plan| out << codec_case(plan) }
    ABSOLUTE_OPERATIONS.each { |entry| out << "        case .#{entry[:id]}: ExampleCodec(request: nil, response: nil)" }
    out << '        }'
    out << '    }'
    out << ''
    out << '    /// The kind of body the operation\'s endpoint type sends, so a check over every operation can hold the'
    out << '    /// generated types to the spec\'s body rules (every `POST` and `PUT` but the logout pair sends a JSON object,'
    out << '    /// client-server-api/_index.md:31-43) without building a request of each.'
    out << '    package static func bodyKind(of operation: OperationID) -> RequestBodyKind {'
    out << '        switch operation {'
    @plans.each { |plan| out << "        case .#{esc(plan.operation.case_name)}: .#{BODY_KIND_CASES.fetch(plan.body.kind)}" }
    ABSOLUTE_OPERATIONS.each { |entry| out << "        case .#{entry[:id]}: .#{entry[:body]}" }
    out << '        }'
    out << '    }'
    out << '}'
    "#{out.join("\n")}\n"
  end

  # The `RequestBodyKind` case of each body plan kind.
  BODY_KIND_CASES = { none: 'none', empty_object: 'json', json: 'json', file: 'file' }.freeze

  def codec_case(plan)
    op = plan.operation
    request =
      if plan.body.kind == :json
        type = plan.body.property.type.spelling
        "{ (view: JSONView) throws(JSONDecodingError) -> JSONValue in try #{type}(json: view).jsonValue() }"
      else
        'nil'
      end
    response =
      if plan.response.kind == :json || (plan.response.kind == :custom && plan.response.round_trip)
        "{ (view: JSONView) throws(JSONDecodingError) -> JSONValue in try #{plan.response.type.spelling}(json: view).jsonValue() }"
      else
        'nil'
      end
    "        case .#{esc(op.case_name)}: ExampleCodec(request: #{request}, response: #{response})"
  end

  def error_kind(codes)
    spec_codes = codes['specCodes'] + codes['identityCodes'] + codes['designCodes']
    payload = {
      'M_UNKNOWN_TOKEN' => ['unknownToken', '(SoftLogout)'],
      'M_LIMIT_EXCEEDED' => ['limitExceeded', '(retryAfter: RetryDelay)'],
      'M_RESOURCE_LIMIT_EXCEEDED' => ['resourceLimitExceeded', '(ResourceLimit)'],
      'M_USER_LIMIT_EXCEEDED' => ['userLimitExceeded', '(UserLimit)'],
      'M_INCOMPATIBLE_ROOM_VERSION' => ['incompatibleRoomVersion', '(RoomVersionId)'],
      'M_WRONG_ROOM_KEYS_VERSION' => ['wrongRoomKeysVersion', '(current: BackupVersionID)']
    }
    out = ['package import FabricCore', '',
           '/// The Matrix error codes of the specification (v1.19: the Client-Server API, then the codes only the',
           '/// Identity Service API names), plus `M_UNKNOWN_POS` of MSC4186, with the',
           '/// payloads their code defines, and the cases the transport adds (generated by',
           '/// `scripts/gen-endpoints.rb` from `Tests/Fixtures/spec/error-codes.json`).',
           'package enum MatrixErrorKind: Sendable, Hashable {']
    spec_codes.each do |code|
      name, payload_text = payload[code] || [lower_camel(code.sub(/\AM_/, '')), '']
      out << "    /// `#{code}`."
      out << "    case #{esc(name)}#{payload_text}"
    end
    out << '    /// A code the specification does not define (a namespaced one), kept verbatim.'
    out << '    case unrecognizedCode(ErrorCode)'
    out << '    /// A 4xx answer without a Matrix error body.'
    out << '    case noMatrixBody'
    out << '    /// An OAuth error (`error` member) from the authorisation server\'s token endpoints.'
    out << '    case oauth(OAuthErrorCode)'
    out << ''
    out << '    /// The case of a code that carries no payload; `nil` for codes with a payload and for codes the'
    out << '    /// specification does not define.'
    out << '    package static func payloadFree(code: String) -> MatrixErrorKind? {'
    out << '        switch code {'
    spec_codes.each do |code|
      next if payload.key?(code)

      out << "        case #{swift_string(code)}: .#{esc(lower_camel(code.sub(/\AM_/, '')))}"
    end
    out << '        default: nil'
    out << '        }'
    out << '    }'
    out << ''
    out << '    /// The code text of the case as the specification spells it; `nil` for the cases that carry none.'
    out << '    package var specCode: String? {'
    out << '        switch self {'
    spec_codes.each do |code|
      name = (payload[code] || [lower_camel(code.sub(/\AM_/, ''))]).first
      out << "        case .#{esc(name)}: #{swift_string(code)}"
    end
    out << '        case .unrecognizedCode(let code): code.rawValue'
    out << '        case .noMatrixBody, .oauth: nil'
    out << '        }'
    out << '    }'
    out << '}'
    "#{out.join("\n")}\n"
  end
end

# ---------------------------------------------------------------------------------------------------------
# The driver.
# ---------------------------------------------------------------------------------------------------------

class Generator
  def initialize(spec_dir)
    @loader = SpecLoader.new(spec_dir)
    @resolver = TypeResolver.new(@loader)
    @operations = SPEC_APIS.flat_map { |api| OperationReader.new(@loader, api).read_all }
    planner = Planner.new(@loader, @resolver)
    @plans = @operations.map { |op| planner.plan(op) }
    @emitter = SwiftEmitter.new(@resolver)
    @fixtures = Fixtures.new(@loader, @plans)
    @catalog = CatalogEmitter.new(@plans, @emitter, @resolver)
  end

  def manifest
    @fixtures.manifest
  end

  def error_codes
    @fixtures.error_codes
  end

  def examples
    @fixtures.examples
  end

  def write_all(root)
    sources = File.join(root, 'Sources/FabricAPI')
    %w[Endpoints Models Generated].each { |dir| FileUtils.rm_rf(File.join(sources, dir)) }
    @plans.each { |plan| write_operation(sources, plan) }
    write_shared(sources)
    write(File.join(sources, 'Generated/OperationID.swift'), @catalog.operation_id)
    write(File.join(sources, 'Generated/EndpointCatalog.swift'), @catalog.catalog)
    write(File.join(sources, 'Generated/MatrixErrorKind.swift'), @catalog.error_kind(JSON.parse(error_codes)))
    fixtures = File.join(root, 'Tests/Fixtures/spec')
    write(File.join(fixtures, 'manifest.json'), "#{manifest}\n")
    write(File.join(fixtures, 'error-codes.json'), "#{error_codes}\n")
    write(File.join(fixtures, 'examples.json'), "#{examples}\n")
    warn "generated #{@plans.length} endpoints, #{@resolver.models.length} models, #{@resolver.enums.length} enums"
  end

  private

  GENERATED_HEADER = "// Generated by scripts/gen-endpoints.rb from the Matrix specification. Edit the generator, not this file.\n\n"

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, path.end_with?('.swift') ? GENERATED_HEADER + text : text)
  end

  def write_operation(sources, plan)
    op = plan.operation
    @emitter.prepare_paths(plan)
    parts = [@emitter.endpoint(plan)]
    parts += @resolver.models.values.select { |m| m.owner == op.id }.map { |m| @emitter.model(m) }
    parts += @resolver.enums.values.select { |e| e.owner == op.id }.map { |e| @emitter.enum(e) }
    body = parts.join("\n\n")
    folder = op.api.folder_prefix + upper_camel(op.file_stem)
    write(File.join(sources, 'Endpoints', folder, "#{op.type_name}.swift"), "#{@emitter.imports(body)}\n\n#{body}\n")
  end

  def write_shared(sources)
    @resolver.models.values.select { |m| m.owner.nil? }.each do |model|
      body = @emitter.model(model)
      write(File.join(sources, 'Models', "#{model.name}.swift"), "#{@emitter.imports(body)}\n\n#{body}\n")
    end
    @resolver.enums.values.select { |e| e.owner.nil? }.each do |decl|
      body = @emitter.enum(decl)
      write(File.join(sources, 'Models', "#{decl.name}.swift"), "#{@emitter.imports(body)}\n\n#{body}\n")
    end
  end
end

options = { spec: ENV['FABRIC_SPEC_DIR'] || File.join(REPOSITORY, '.tools/matrix-spec'), mode: :write }
OptionParser.new do |parser|
  parser.on('--spec DIR') { |dir| options[:spec] = dir }
  parser.on('--manifest') { options[:mode] = :manifest }
  parser.on('--error-codes') { options[:mode] = :error_codes }
  parser.on('--examples') { options[:mode] = :examples }
end.parse!

generator = Generator.new(options[:spec])
case options[:mode]
when :manifest then puts generator.manifest
when :error_codes then puts generator.error_codes
when :examples then puts generator.examples
else generator.write_all(REPOSITORY)
end
