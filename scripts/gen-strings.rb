#!/usr/bin/env ruby
# frozen_string_literal: true

# Generates the typed L10n entry points of FabricStrings from the base strings (ES 1.8.13, PLAN W1.4).
#
# Usage: scripts/gen-strings.rb [--input FILE] [--plurals FILE] [--output FILE] [--check]
#
#   --input FILE    the base strings, default Localization/en.strings
#   --plurals FILE  the plural forms of the base strings, default the input with the extension .stringsdict
#                   (Localization/en.stringsdict); a missing file means no string has plural forms
#   --output FILE   the generated Swift file, default Sources/FabricStrings/Generated/L10n.generated.swift
#   --check         write nothing; exit 1 when a generated file differs from what would be generated
#
# Besides the file of every key, it writes one small file into each module that shows only a few strings: for each
# `module-keys/<Module>.txt` beside the input (Localization/module-keys), `Sources/<Module>/Generated/L10n.generated.swift`
# in the folder above the input's, with an internal `L10nKey` and `L10n` holding only the keys listed there. Such a
# module (FabricNotify, FabricAgentRole) depends only on FabricStringsBase, so a new string for the window does not
# rebuild it or anything above it but the window; a key it uses and does not list fails to compile in it, naming the
# key ("type 'L10n' has no member ..."). A list is one key per line in alphabetical order, `#` starting a comment; the
# generator refuses a key the strings file lacks, a key listed twice or out of order, a list for FabricStrings or for
# a module without a folder under Sources, and in --check mode a generated module file whose list is gone.
#
# The input is an Apple .strings file in which every entry carries a description comment and, when the string
# has placeholders, an `@args name:kind, ...` comment naming each positional argument (see the header of
# Localization/en.strings). The generator is strict: a malformed file, a placeholder that is not %N$@ or %N$d,
# arguments that disagree with the placeholders, a duplicate or Swift-reserved key, or an entry without a
# description stops generation with the file, line and reason on standard error and exit status 1, so the
# typed functions can never disagree with the base format. FabricStringsTests is the stamp test (BB G7): it runs
# this script with --check, so a checked-in file that differs from what the strings file generates fails.
#
# A string that changes with a count ("1 conversation", "2 conversations") has its forms in the plural file, in
# Apple's .stringsdict format: per key, NSStringLocalizedFormatKey is exactly one plural variable `%N$#@name@`, and
# the variable is an NSStringPluralRuleType over value type `d` with an `other` form and optionally `one` and `zero`
# forms, the categories English uses (CLDR) plus Apple's explicit zero. The `other` form must be the key's value in
# the strings file, every form uses the key's other arguments, and only the counting argument N may be left out. The
# generated `L10nKey.pluralForms` carries the `zero` and `one` forms; `L10nPluralForms` chooses among them.
#
# The output holds nothing computed from the file as a whole (no digest, no count): adding, changing or removing
# one entry changes only that entry's lines, so two branches that each add strings in different places merge
# without a conflict in the generated file, as they do in the strings file.

require 'fileutils'
require 'json'
require 'optparse'

ROOT = File.expand_path('..', __dir__)
DEFAULT_INPUT = File.join(ROOT, 'Localization', 'en.strings')
DEFAULT_OUTPUT = File.join(ROOT, 'Sources', 'FabricStrings', 'Generated', 'L10n.generated.swift')
# The module that holds every key, beside which no module list may name it.
ALL_KEYS_MODULE = 'FabricStrings'
# Where a module's own generated file goes inside its folder.
MODULE_OUTPUT = File.join('Generated', 'L10n.generated.swift')

# Swift words that cannot be a function or argument name without backticks.
SWIFT_RESERVED = %w[
  Any Protocol Self Type actor any as associatedtype async await borrowing break case catch class consume
  consuming continue copy default defer deinit do else enum extension fallthrough false fileprivate for func
  guard if import in indirect init inout internal is let macro nil nonisolated open operator package private
  precedencegroup protocol public repeat rethrows return self some static struct subscript super switch throw
  throws true try typealias var where while resolver
].freeze

# A failure that names the line of the input it came from.
class StringsError < StandardError
  attr_reader :line

  def initialize(line, message)
    super(message)
    @line = line
  end
end

# One argument of a string: its Swift label and what kind of value it carries.
Arg = Struct.new(:name, :kind)

# One entry of the strings file with everything the generator needs; `forms` is nil or the plural forms.
Entry = Struct.new(:key, :line, :description, :segments, :args, :forms)

# The plural forms of an entry: the position of the counting argument and the segments of each form by category.
Forms = Struct.new(:selector, :by_category)

# A failure in the plural file, which names the key it came from rather than a line.
class PluralsError < StandardError; end

# Reads the .strings grammar: comments, and "key" = "value"; entries.
class StringsParser
  RawEntry = Struct.new(:key, :value, :line, :comments)

  def initialize(text)
    @text = text
    @pos = 0
    @line = 1
  end

  # Every raw entry in file order, each with the comments directly above it.
  def parse
    entries = []
    pending = []
    loop do
      newlines = skip_space
      pending = [] if newlines >= 2
      break if @pos >= @text.length

      if @text[@pos, 2] == '/*'
        pending << block_comment
      elsif @text[@pos, 2] == '//'
        pending << line_comment
      elsif @text[@pos] == '"'
        entries << entry(pending)
        pending = []
      else
        raise StringsError.new(@line, "unexpected #{@text[@pos].inspect}, expected a comment or an entry")
      end
    end
    entries
  end

  private

  def advance(count = 1)
    count.times do
      @line += 1 if @text[@pos] == "\n"
      @pos += 1
    end
  end

  # Skips whitespace and returns how many line breaks it contained.
  def skip_space
    newlines = 0
    while @pos < @text.length && @text[@pos] =~ /\s/
      newlines += 1 if @text[@pos] == "\n"
      advance
    end
    newlines
  end

  def block_comment
    start = @line
    close = @text.index('*/', @pos + 2)
    raise StringsError.new(start, 'unterminated /* comment') if close.nil?

    body = @text[(@pos + 2)...close]
    advance(close + 2 - @pos)
    body.lines.map(&:strip).reject(&:empty?)
  end

  def line_comment
    stop = @text.index("\n", @pos) || @text.length
    body = @text[(@pos + 2)...stop]
    advance(stop - @pos)
    [body.strip].reject(&:empty?)
  end

  def entry(comments)
    line = @line
    key = quoted
    skip_space
    expect('=')
    skip_space
    value = quoted
    skip_space
    expect(';')
    RawEntry.new(key, value, line, comments.flatten)
  end

  def expect(char)
    raise StringsError.new(@line, "expected #{char.inspect}") unless @text[@pos] == char

    advance
  end

  def quoted
    start = @line
    advance
    result = +''
    loop do
      char = @text[@pos]
      raise StringsError.new(start, 'unterminated string') if char.nil?

      if char == '"'
        advance
        return result
      elsif char == '\\'
        advance
        result << escape
      else
        result << char
        advance
      end
    end
  end

  def escape
    char = @text[@pos]
    advance
    case char
    when '"', '\\' then char
    when 'n' then "\n"
    when 't' then "\t"
    when 'r' then "\r"
    when 'U'
      hex = @text[@pos, 4].to_s[/\A\h{1,4}/]
      raise StringsError.new(@line, 'a \\U escape needs one to four hex digits') if hex.nil?

      advance(hex.length)
      [hex.to_i(16)].pack('U')
    else
      raise StringsError.new(@line, "unsupported escape \\#{char}")
    end
  end
end

# Turns raw entries into validated entries.
class Catalog
  KINDS = { 'user' => '@', 'text' => '@', 'int' => 'd' }.freeze
  IDENTIFIER = /\A[a-z][A-Za-z0-9]*\z/.freeze

  def self.build(raw_entries)
    raise StringsError.new(1, 'the strings file has no entries') if raw_entries.empty?

    seen = {}
    raw_entries.map do |raw|
      previous = seen[raw.key]
      raise StringsError.new(raw.line, "duplicate key #{raw.key} (first on line #{previous})") if previous

      seen[raw.key] = raw.line
      validate(raw)
    end
  end

  def self.validate(raw)
    check_identifier(raw.line, raw.key, 'key')
    description = raw.comments.reject { |c| c.start_with?('@args') }
    directives = raw.comments.select { |c| c.start_with?('@args') }
    raise StringsError.new(raw.line, "#{raw.key} has no description comment") if description.empty?
    raise StringsError.new(raw.line, "#{raw.key} has more than one @args comment") if directives.length > 1

    segments = segments_of(raw)
    specifiers = placeholder_specifiers(raw, segments)
    args = arguments_of(raw, directives.first, specifiers)
    Entry.new(raw.key, raw.line, description, segments, args)
  end

  def self.check_identifier(line, name, what)
    raise StringsError.new(line, "#{what} #{name.inspect} is not lowerCamelCase") unless name =~ IDENTIFIER
    raise StringsError.new(line, "#{what} #{name.inspect} is reserved in Swift") if SWIFT_RESERVED.include?(name)
  end

  # The value as literal text and placeholder segments, rejecting anything that is not %%, %N$@ or %N$d.
  def self.segments_of(raw)
    segments = []
    literal = +''
    rest = raw.value
    until rest.empty?
      char = rest[0]
      rest = rest[1..]
      if char != '%'
        literal << char
        next
      end
      if rest.start_with?('%')
        literal << '%'
        rest = rest[1..]
        next
      end
      match = rest.match(/\A([1-9][0-9]?)\$([@d])/)
      raise StringsError.new(raw.line, "#{raw.key}: unsupported placeholder near %#{rest[0, 6]}") if match.nil?

      segments << [:literal, literal] unless literal.empty?
      literal = +''
      segments << [:placeholder, match[1].to_i, match[2]]
      rest = rest[match[0].length..]
    end
    segments << [:literal, literal] unless literal.empty?
    visible = segments.any? { |s| s[0] == :placeholder || s[1] =~ /\S/ }
    raise StringsError.new(raw.line, "#{raw.key} renders as blank text") unless visible

    segments
  end

  # The specifier of each position, which must be exactly 1 through n with one kind each.
  def self.placeholder_specifiers(raw, segments)
    kinds = {}
    segments.each do |segment|
      next unless segment[0] == :placeholder

      known = kinds[segment[1]]
      if known && known != segment[2]
        raise StringsError.new(raw.line, "#{raw.key}: position #{segment[1]} is used as both %@ and %d")
      end

      kinds[segment[1]] = segment[2]
    end
    unless kinds.keys.sort == (1..kinds.length).to_a
      raise StringsError.new(raw.line, "#{raw.key}: placeholder positions must be 1 through #{kinds.length}")
    end

    (1..kinds.length).map { |position| kinds[position] }
  end

  def self.arguments_of(raw, directive, specifiers)
    if directive.nil?
      return [] if specifiers.empty?

      raise StringsError.new(raw.line, "#{raw.key} has placeholders but no @args comment")
    end
    raise StringsError.new(raw.line, "#{raw.key} has an @args comment but no placeholders") if specifiers.empty?

    declared = directive.sub(/\A@args\s*/, '').split(',').map(&:strip)
    unless declared.length == specifiers.length
      raise StringsError.new(raw.line, "#{raw.key}: @args lists #{declared.length} arguments for #{specifiers.length} placeholders")
    end

    names = {}
    declared.each_with_index.map do |item, index|
      name, kind = item.split(':', 2).map { |part| part.to_s.strip }
      unless KINDS.key?(kind)
        raise StringsError.new(raw.line, "#{raw.key}: argument #{item.inspect} needs a kind of user, text or int")
      end
      unless KINDS[kind] == specifiers[index]
        raise StringsError.new(raw.line, "#{raw.key}: argument #{name} is #{kind} but position #{index + 1} is %#{specifiers[index]}")
      end

      check_identifier(raw.line, name, 'argument name')
      raise StringsError.new(raw.line, "#{raw.key}: argument name #{name} is used twice") if names[name]

      names[name] = true
      Arg.new(name, kind)
    end
  end
end

# Reads the plural file and attaches the forms it gives to the entries of the strings file.
class Plurals
  FORMAT_KEY = 'NSStringLocalizedFormatKey'
  SPEC_KEY = 'NSStringFormatSpecTypeKey'
  VALUE_KEY = 'NSStringFormatValueTypeKey'
  CATEGORIES = %w[zero one other].freeze
  # The categories of Apple's format that English never selects.
  OTHER_LANGUAGE_CATEGORIES = %w[two few many].freeze
  FormSource = Struct.new(:key, :value, :line)

  # The plural file as a dictionary, through plutil so the XML, binary and JSON forms of a property list all read.
  def self.read(path)
    output = IO.popen(['/usr/bin/plutil', '-convert', 'json', '-o', '-', '--', path], err: %i[child out], &:read)
    raise PluralsError, 'is not a property list' unless $?.success?

    table = JSON.parse(output)
    raise PluralsError, 'is not a dictionary of keys' unless table.is_a?(Hash)

    table
  end

  def self.attach(entries, table)
    by_key = entries.map { |entry| [entry.key, entry] }.to_h
    table.keys.sort.each do |key|
      entry = by_key[key]
      raise PluralsError, "#{key} is not a key of the strings file" if entry.nil?

      entry.forms = forms_of(entry, table[key])
    end
    entries
  end

  def self.forms_of(entry, raw)
    key = entry.key
    raise PluralsError, "#{key} is not a dictionary" unless raw.is_a?(Hash)

    match = raw[FORMAT_KEY].to_s.match(/\A%([1-9][0-9]?)\$#@([A-Za-z][A-Za-z0-9_]*)@\z/)
    raise PluralsError, "#{key}: the format must be one plural variable, %N$#@name@, and nothing else" if match.nil?

    selector = match[1].to_i
    variable = match[2]
    extra = raw.keys - [FORMAT_KEY, variable]
    raise PluralsError, "#{key}: unexpected #{extra.first}" unless extra.empty?

    argument = entry.args[selector - 1]
    raise PluralsError, "#{key}: argument #{selector} is not an int argument" unless argument && argument.kind == 'int'

    rule = raw[variable]
    raise PluralsError, "#{key}: the variable #{variable} is missing" unless rule.is_a?(Hash)
    raise PluralsError, "#{key}: #{variable} is not a NSStringPluralRuleType" unless rule[SPEC_KEY] == 'NSStringPluralRuleType'
    raise PluralsError, "#{key}: #{variable} must have the value type d" unless rule[VALUE_KEY] == 'd'

    by_category = {}
    (rule.keys - [SPEC_KEY, VALUE_KEY]).each do |category|
      if OTHER_LANGUAGE_CATEGORIES.include?(category)
        raise PluralsError, "#{key}: a #{category} form, which English never uses; the base forms are zero, one and other"
      end
      raise PluralsError, "#{key}: unknown form #{category}" unless CATEGORIES.include?(category)
      raise PluralsError, "#{key}: the #{category} form is not text" unless rule[category].is_a?(String)

      by_category[category] = form_segments(entry, category, rule[category], selector)
    end
    raise PluralsError, "#{key}: there is no other form" unless by_category.key?('other')
    unless by_category['other'] == entry.segments
      raise PluralsError, "#{key}: the other form differs from the key's value in the strings file"
    end

    Forms.new(selector, by_category.reject { |category, _| category == 'other' })
  end

  # The segments of one form, which uses the entry's arguments with their kinds and may leave out only the count.
  def self.form_segments(entry, category, text, selector)
    segments = begin
      Catalog.segments_of(FormSource.new(entry.key, text, entry.line))
    rescue StringsError => e
      raise PluralsError, "#{entry.key} #{category} form: #{e.message}"
    end
    expected = entry.segments.select { |s| s[0] == :placeholder }.map { |s| [s[1], s[2]] }.uniq
    used = segments.select { |s| s[0] == :placeholder }.map { |s| [s[1], s[2]] }.uniq
    unless (used - expected).empty?
      raise PluralsError, "#{entry.key} #{category} form: %#{(used - expected).first.join('$')} is not an argument of the key"
    end
    missing = (expected - used).reject { |position, _| position == selector }
    unless missing.empty?
      raise PluralsError, "#{entry.key} #{category} form: leaves out %#{missing.first.join('$')}"
    end

    segments
  end
end

# Renders a Swift file: the file of every key (`module` nil), or one module's file of the keys listed for it.
class SwiftWriter
  SWIFT_TYPE = { 'user' => 'UserText', 'text' => 'String', 'int' => 'Int' }.freeze
  SWIFT_CASE = { 'user' => '.user', 'text' => '.plain', 'int' => '.integer' }.freeze
  SWIFT_KIND = { '@' => '.text', 'd' => '.integer' }.freeze
  ARG_NOTE = {
    'user' => 'User text for `%%%d$@`, isolated for bidirectional rendering.',
    'text' => 'Text for `%%%d$@`, isolated for bidirectional rendering.',
    'int' => 'The integer for `%%%d$d`.'
  }.freeze

  def initialize(entries, module_name: nil)
    @entries = entries
    @module = module_name
    # The access of the declarations: package for the file every window module imports, internal in a module's own.
    @access = module_name ? '' : 'package '
  end

  def render
    [header, keys, module_render, entry_points].join
  end

  private

  def literal(text)
    escaped = text.each_char.map do |char|
      case char
      when '\\' then '\\\\'
      when '"' then '\\"'
      when "\n" then '\\n'
      when "\r" then '\\r'
      when "\t" then '\\t'
      else
        char =~ /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/ ? format('\\u{%X}', char.ord) : char
      end
    end
    "\"#{escaped.join}\""
  end

  def doc(lines, indent)
    lines.map { |line| "#{' ' * indent}/// #{line}" }.join("\n")
  end

  def header
    return module_header if @module

    <<~SWIFT
      // Generated by scripts/gen-strings.rb from Localization/en.strings. Do not edit: change the strings file
      // and run the script again.

      package import FabricCore
      package import FabricStringsBase

    SWIFT
  end

  def module_header
    <<~SWIFT
      // Generated by scripts/gen-strings.rb from Localization/en.strings and the keys listed for #{@module} in
      // Localization/module-keys/#{@module}.txt. Do not edit: change those files and run the script again.

      internal import FabricCore
      internal import FabricStringsBase

    SWIFT
  end

  # The doc comment of the key list.
  def keys_doc
    return <<~SWIFT.chomp if @module.nil?
      /// Every localisable string, one case per key of `Localization/en.strings`.
      ///
      /// The raw value is the key in the translation tables. `base` is the English template compiled into
      /// the binary, so a key can never be missing at run time.
    SWIFT

    <<~SWIFT.chomp
      /// The strings #{@module} shows, one case per key listed in `Localization/module-keys/#{@module}.txt`.
      ///
      /// The raw value is the key in the translation tables. `base` is the English template compiled into
      /// the binary, so a key can never be missing at run time. A key used here and not listed does not compile.
    SWIFT
  end

  # The resolver's entry for this file's keys, which the file of every key has in FabricStrings' own source.
  def module_render
    return '' if @module.nil?

    <<~SWIFT
      /// The resolver's entry for the keys of #{@module}, so a key can be written as `.inviteBody`.
      extension L10nResolver {
          /// `key` formatted with `arguments`; the typed functions below and the module's own lookups call it.
          func render(_ key: L10nKey, arguments: [L10nArgument]) -> String {
              render(key: key, arguments: arguments)
          }
      }

    SWIFT
  end

  def keys
    cases = @entries.map { |entry| "#{doc(entry.description, 4)}\n    case #{entry.key}" }.join("\n\n")
    bases = @entries.map do |entry|
      label = "        case .#{entry.key}:"
      if entry.args.empty?
        # Validation leaves exactly one literal for a key with no arguments.
        _, text = entry.segments.fetch(0)
        "#{label} return .literal(#{literal(text)})"
      else
        "#{label}\n#{template(entry.segments, 12, prefix: 'return ')}"
      end
    end.join("\n")
    <<~SWIFT
      #{keys_doc}
      #{@access}enum L10nKey: String, CaseIterable, Sendable#{@module ? ', L10nKeyed' : ''} {
      #{cases}

          /// The English template of the key, parsed at generation time.
          #{@access}var base: L10nTemplate {
              switch self {
      #{bases}
              }
          }

          /// The forms the key takes by count in English, from `Localization/en.stringsdict`; nil for a key that reads
          /// the same for every count.
          #{@access}var pluralForms: L10nPluralForms? {
      #{plural_forms}
          }
      }

    SWIFT
  end

  def template(segments, indent, prefix: '')
    lines = segments.map do |segment|
      if segment[0] == :literal
        "#{' ' * (indent + 4)}.literal(#{literal(segment[1])}),"
      else
        "#{' ' * (indent + 4)}.placeholder(L10nPlaceholder(position: .p#{segment[1]}, kind: #{SWIFT_KIND[segment[2]]})),"
      end
    end
    "#{' ' * indent}#{prefix}L10nTemplate(segments: [\n#{lines.join("\n")}\n#{' ' * indent}])"
  end

  # The body of `pluralForms`: a switch over the keys with forms, or nil when no key has any.
  def plural_forms
    plural = @entries.select(&:forms)
    return '        nil' if plural.empty?

    cases = plural.map do |entry|
      forms = %w[zero one].map do |category|
        segments = entry.forms.by_category[category]
        value = segments ? "\n#{template(segments, 20)}" : ' nil'
        "                #{category}:#{value}"
      end
      "        case .#{entry.key}:\n            L10nPluralForms(\n                selector: .p#{entry.forms.selector},\n" \
        "#{forms.join(",\n")})"
    end
    "        switch self {\n#{cases.join("\n")}\n        default:\n            nil\n        }"
  end

  def entry_points
    functions = @entries.map { |entry| function(entry) }.join("\n\n")
    <<~SWIFT
      /// Typed entry points to every string, one function per key with typed positional parameters.
      ///
      /// Pass a resolver to choose translations or use the default from the main bundle.
      /// Each function formats the key's template for the language the resolver chose, in one pass, with the
      /// arguments inserted and never re-scanned; a translation whose placeholders differ from the base is not
      /// used (C98, C104).
      ///
      /// ```swift
      /// let text = L10n.inviteBody(inviter: UserText("Ada"))
      /// ```
      #{@access}enum L10n {
      #{functions}
      }
    SWIFT
  end

  def function(entry)
    parameters = entry.args.map { |arg| "#{arg.name}: #{SWIFT_TYPE[arg.kind]}" } + ['resolver: L10nResolver = .main']
    values = entry.args.map { |arg| "#{SWIFT_CASE[arg.kind]}(#{arg.name})" }
    lines = entry.description.map { |line| "/// #{line}" }
    lines.concat(['///', '/// - Parameters:']) unless entry.args.empty?
    entry.args.each_with_index do |arg, index|
      lines << "///   - #{arg.name}: #{format(ARG_NOTE[arg.kind], index + 1)}"
    end
    lines << "#{@access}static func #{entry.key}(#{parameters.join(', ')}) -> String {"
    lines << "    resolver.render(.#{entry.key}, arguments: [#{values.join(', ')}])"
    lines << '}'
    lines.map { |line| "    #{line}" }.join("\n")
  end
end

# A failure in a module's key list, which names the list and the line it came from.
class ModuleKeysError < StandardError
  attr_reader :path, :line

  def initialize(path, line, message)
    super(message)
    @path = path
    @line = line
  end
end

# The key lists of the modules that show only a few strings, and the files generated from them.
class ModuleKeys
  # The lists in `module-keys` beside the input, each as [module, path, keys]; none when the folder is absent.
  def self.read(input, entries)
    folder = File.join(File.dirname(input), 'module-keys')
    return [] unless File.directory?(folder)

    known = entries.map(&:key).to_h { |key| [key, true] }
    sources = sources_folder(input)
    Dir.glob(File.join(folder, '*')).sort.map do |path|
      name = File.basename(path)
      raise ModuleKeysError.new(path, 1, "#{name} is not a <Module>.txt list") unless name =~ /\AFabric[A-Za-z0-9]+\.txt\z/

      module_name = name.delete_suffix('.txt')
      if module_name == ALL_KEYS_MODULE
        raise ModuleKeysError.new(path, 1, "#{ALL_KEYS_MODULE} holds every key and takes no list")
      end
      unless File.directory?(File.join(sources, module_name))
        raise ModuleKeysError.new(path, 1, "there is no module #{module_name} under #{sources} to hold its keys")
      end

      [module_name, path, keys_of(path, known)]
    end
  end

  # The keys of one list, checked against the strings file.
  def self.keys_of(path, known)
    keys = []
    File.readlines(path, chomp: true).each_with_index do |raw, index|
      line = raw.sub(/#.*/, '').strip
      next if line.empty?

      number = index + 1
      raise ModuleKeysError.new(path, number, "#{line.inspect} is not a key") unless line =~ Catalog::IDENTIFIER
      raise ModuleKeysError.new(path, number, "#{line} is not a key of the strings file") unless known[line]
      raise ModuleKeysError.new(path, number, "#{line} is listed twice") if keys.include?(line)
      if keys.last && keys.last > line
        raise ModuleKeysError.new(path, number, "#{line} is out of alphabetical order (after #{keys.last})")
      end

      keys << line
    end
    raise ModuleKeysError.new(path, 1, 'the list has no keys') if keys.empty?

    keys
  end

  # The Sources folder of the package the input belongs to: beside the input's folder.
  def self.sources_folder(input)
    File.join(File.dirname(File.dirname(input)), 'Sources')
  end

  # Generated module files under Sources that no list produces any more.
  def self.orphans(input, listed)
    return [] unless File.directory?(File.join(File.dirname(input), 'module-keys'))

    Dir.glob(File.join(sources_folder(input), '*', MODULE_OUTPUT)).sort.reject do |path|
      module_name = File.basename(File.dirname(File.dirname(path)))
      module_name == ALL_KEYS_MODULE || listed.include?(module_name) ||
        !File.read(path, 64).to_s.start_with?('// Generated by scripts/gen-strings.rb')
    end
  end
end

def run(options)
  input = File.binread(options[:input]).force_encoding(Encoding::UTF_8)
  raise StringsError.new(1, 'the strings file is not valid UTF-8') unless input.valid_encoding?

  entries = Catalog.build(StringsParser.new(input).parse)
  begin
    Plurals.attach(entries, Plurals.read(options[:plurals])) if File.exist?(options[:plurals])
  rescue PluralsError => e
    warn "gen-strings: #{options[:plurals]}: #{e.message}"
    exit 1
  end
  modules = ModuleKeys.read(options[:input], entries)
  outputs = { options[:output] => SwiftWriter.new(entries).render }
  modules.each do |module_name, _, keys|
    listed = entries.select { |entry| keys.include?(entry.key) }
    path = File.join(ModuleKeys.sources_folder(options[:input]), module_name, MODULE_OUTPUT)
    outputs[path] = SwiftWriter.new(listed, module_name: module_name).render
  end
  orphans = ModuleKeys.orphans(options[:input], modules.map(&:first))
  stale = outputs.reject do |path, generated|
    File.exist?(path) && File.binread(path).force_encoding(Encoding::UTF_8) == generated
  end
  if options[:check]
    return if stale.empty? && orphans.empty?

    stale.each_key { |path| warn "gen-strings: #{path} is out of date; run scripts/gen-strings.rb" }
    orphans.each { |path| warn "gen-strings: #{path} has no key list in module-keys any more; run scripts/gen-strings.rb" }
    exit 1
  end
  stale.each do |path, generated|
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, generated)
  end
  orphans.each { |path| File.delete(path) }
end

options = { input: DEFAULT_INPUT, plurals: nil, output: DEFAULT_OUTPUT, check: false }
OptionParser.new do |parser|
  parser.on('--input FILE') { |value| options[:input] = File.expand_path(value) }
  parser.on('--plurals FILE') { |value| options[:plurals] = File.expand_path(value) }
  parser.on('--output FILE') { |value| options[:output] = File.expand_path(value) }
  parser.on('--check') { options[:check] = true }
end.parse!
options[:plurals] ||= options[:input].sub(/\.strings\z/, '') + '.stringsdict'

begin
  run(options)
rescue StringsError => e
  warn "gen-strings: #{options[:input]}:#{e.line}: #{e.message}"
  exit 1
rescue ModuleKeysError => e
  warn "gen-strings: #{e.path}:#{e.line}: #{e.message}"
  exit 1
rescue SystemCallError => e
  warn "gen-strings: #{e.message}"
  exit 1
end
