# frozen_string_literal: true

module Rhoella
  class Error < StandardError; end
  class ParseError < Error; end
  class ResolutionError < Error; end
  # Raised by a registered function when its arguments are invalid
  # (wrong arity, non-numeric input). The formatter renders the
  # function-name fallback `FN()` (no braces — upstream's argument-error
  # shape, distinct from the `{FN()}` unknown-function fallback); any
  # other exception propagates, because it is a bug in the callable.
  class FunctionError < Error; end
  # Raised by the sealed CLDR package when it cannot serve a request
  # (a locale or ruleset the package does not carry, a checksum
  # mismatch against the manifest seal) — loud, never silently wrong.
  class CldrError < Error; end

  # The default function registry a Bundle starts with: the ISO-style
  # set the fleet needs first. Registration is explicit — a Bundle's
  # registry is the ONLY source of function behavior (the resolver has
  # no hard-coded builtins), and an unregistered name keeps the
  # `{FN()}` fallback. Hosts add their own with Bundle#register.
  module Functions
    # NUMBER: fluent NUMBER semantics for the default en-US locale —
    # group separators every three integer digits, half-up rounding to
    # `maximumFractionDigits` (default 3, the Intl default), zero-padded
    # to `minimumFractionDigits` (default 0) and `minimumIntegerDigits`
    # (default 1). `useGrouping: false` disables the separators;
    # unknown options are ignored. The value is decimal-string math —
    # no Float precision artifacts. `locale:` localizes the decimal and
    # group signs against the sealed CLDR package's number-symbols
    # record (rhoella-cldr#1) — grouping honors the record's
    # minimumGroupingDigits and the pattern's group size, and the
    # minus sign comes from the record; a locale the package lacks
    # raises CldrError (loud, never silently en-US). Without the option
    # the package is never touched.
    NUMBER = lambda do |value, **opts|
      match = /\A(-?)(\d+)(?:\.(\d+))?\z/.match(value.to_s.strip)
      raise FunctionError, "NUMBER expects a number, got #{value.inspect}" unless match

      symbols = nil
      if (locale = opts["locale"])
        symbols = Cldr.number_symbols(locale) or
          raise CldrError, "no baked number symbols for locale #{locale.inspect} " \
                           "(package carries: #{Cldr.locales.join(', ')})"
      end
      decimal = symbols ? symbols["symbols"]["decimal"] : "."
      group = symbols ? symbols["symbols"]["group"] : ","
      minus = symbols ? symbols["symbols"]["minusSign"] : "-"

      sign, int, frac = match[1], match[2], match[3] || ""
      sign = minus if sign == "-" && symbols
      max_frac = [digits(opts["maximumFractionDigits"]) || 3, 0].max
      min_frac = [digits(opts["minimumFractionDigits"]) || 0, 0].max
      max_frac = min_frac if max_frac < min_frac

      # Round the magnitude half-up at max_frac fraction digits: keep
      # int+frac padded to exactly int.length + max_frac digits, look at
      # the first dropped digit.
      all = int + frac.ljust(max_frac, "0")
      keep = int.length + max_frac
      dropped = all[keep]
      scaled = Integer(all[0, keep].sub(/\A0+(?=\d)/, ""))
      scaled += 1 if dropped && dropped >= "5"
      scale = 10**max_frac
      frac_str = max_frac.positive? ? (scaled % scale).to_s.rjust(max_frac, "0") : ""
      int_str = (scaled / scale).to_s

      frac_str = frac_str.sub(/0+\z/, "")
      frac_str = frac_str.ljust(min_frac, "0") if frac_str.length < min_frac
      min_int = [digits(opts["minimumIntegerDigits"]) || 1, 0].max
      int_str = int_str.rjust(min_int, "0")
      unless opts["useGrouping"].to_s.casecmp("false").zero?
        width = symbols ? group_width(symbols) : 3
        min_digits = symbols ? symbols["minimum_grouping_digits"].to_i : 1
        if int_str.length >= width + min_digits
          int_str = int_str.gsub(/(\d)(?=(\d{#{width}})+$)/, "\\1#{group}")
        end
      end
      "#{sign}#{int_str}#{frac_str.empty? ? "" : "#{decimal}#{frac_str}"}"
    end

    # SPELLOUT: RBNF-backed number spelling over the sealed CLDR
    # package — `SPELLOUT($n, locale: "ja", ruleset: "spellout-cardinal")`.
    # The ruleset defaults to the locale's citation cardinal (the
    # artifact's role: spellout-cardinal, or the CLDR-marked citation
    # form — masculine/sinokorean where the locale genders them); any
    # other baked ruleset name is addressable. Invalid number arguments
    # raise FunctionError (the `SPELLOUT()` fallback, like NUMBER); a
    # locale or ruleset the package lacks, or rule syntax the evaluator
    # does not implement, raises CldrError — loud, never silently wrong.
    SPELLOUT = lambda do |value, **opts|
      raise FunctionError, "SPELLOUT expects a number, got #{value.inspect}" unless number?(value)

      Cldr.spellout(integer!(value),
                    locale: opts.fetch("locale", "en-US"),
                    ruleset: opts.fetch("ruleset", "spellout-cardinal"))
    end

    # ORDINAL: the spellout-ordinal surface ("1st"→"first", ja "第…"),
    # defaulting to the locale's citation ordinal role; per-label key
    # overrides flow from catalogs as term attributes.
    ORDINAL = lambda do |value, **opts|
      raise FunctionError, "ORDINAL expects a number, got #{value.inspect}" unless number?(value)

      Cldr.ordinal(integer!(value),
                   locale: opts.fetch("locale", "en-US"),
                   ruleset: opts.fetch("ruleset", "spellout-ordinal"))
    end

    # LIST: fluent's list-conjunction builtin over the baked CLDR
    # listPatterns — `LIST($items, conj: "and"/"or"/"unit")` joins
    # already-localized items with the locale's start/middle/end/"2"
    # pairs (the host localizes; rhoella only joins). Items arrive as a
    # Fluent list variable (rendered ", "-joined — see Formatter) or a
    # literal string of the same shape; locales the package lacks fall
    # back to the bare ", " join (the plurals fallback law).
    LIST = lambda do |value, **opts|
      items = value.is_a?(Array) ? value.map(&:to_s) : value.to_s.split(", ")
      Cldr.list(items,
                locale: opts.fetch("locale", "en-US"),
                conj: opts.fetch("conj", "and"),
                style: opts.fetch("style", "standard"))
    end

    def self.digits(option)
      Integer(option.to_s) if option.to_s.match?(/\A-?\d+\z/)
    end

    # The decimal pattern's primary group size ("#,##0.###" → 3; no
    # separator → 0, never grouped).
    def self.group_width(symbols)
      int_part = symbols["decimal_pattern"].split(".", 2).first
      tail = int_part.split(",", -1).last
      tail.length
    end

    def self.number?(value)
      value.to_s.strip.match?(/\A-?\d+(\.\d+)?\z/)
    end

    def self.integer!(value)
      Integer(value.to_s.strip, 10)
    rescue ArgumentError
      raise FunctionError, "expects an integer, got #{value.inspect}"
    end

    DEFAULT = {
      "NUMBER" => NUMBER,
      "SPELLOUT" => SPELLOUT,
      "ORDINAL" => ORDINAL,
      "LIST" => LIST,
    }.freeze
  end

  # The sealed CLDR data package (the optional rhoella-cldr companion
  # gem — resolved by explicit path, the installed gem, or
  # ENV["RHOELLA_CLDR_DATA"]) and the RBNF evaluator: lazy,
  # checksum-verified loads of the baked locale data — spellout,
  # ordinals, calendar symbols, list patterns, plural rules. Only the
  # locale surfaces (and the numeric plural SELECT arm) read it;
  # resolution without them never touches the package.
  autoload :Cldr, "rhoella/cldr"
  autoload :Rbnf, "rhoella/rbnf"

  # CLDR cardinal plural rules (package-fed compact rule strings, no
  # ICU): the selector engine resolves [one]/[other]-style variant keys
  # against the bundle locale.
  autoload :PluralRules, "rhoella/plural_rules"

  # The UTS#10 collation comparator (rhoella#27) over the sealed root
  # table: Rhoella::Collation.compare / sort_key — data resolves via
  # the rhoella-cldr gem's sealed package (explicit path, gem, or
  # ENV["RHOELLA_COLLATION_DATA"]).
  autoload :Collation, "rhoella/collation"

  # The Rust-core binding (magnus, the owner ruling 2026-12-05): the
  # engine when the extension is installed; RHOELLA_ENGINE=ruby forces
  # the reference above (the conformance-vector generator does).
  autoload :Native, "rhoella/native"

  # ---------------------------------------------------------------------------
  # The CLDR engine API (Kaleidl-style module functions): the audited
  # surface every consumer of the twitter_cldr replacement calls.
  # ---------------------------------------------------------------------------

  # RBNF-backed number spelling: Rhoella.spellout(42, locale: "ja") →
  # "四十二". `ruleset:` selects a baked ruleset ("spellout-cardinal" is
  # the locale's citation cardinal; "spellout-ordinal" and friends are
  # addressable). Raises Rhoella::CldrError for locales or rulesets the
  # package lacks and for rule syntax beyond the evaluator's documented
  # subset — never silently wrong.
  def self.spellout(number, locale: "en-US", ruleset: "spellout-cardinal")
    return Native.spellout(number, locale, ruleset) if Native.active?

    Cldr.spellout(number, locale: locale, ruleset: ruleset)
  end

  # The ordinal surface: Rhoella.ordinal(1) → "first"; ja/zh ordinate
  # forms come from their baked roles. `ruleset:` selects a baked
  # ruleset (default "spellout-ordinal", the citation ordinal).
  def self.ordinal(number, locale: "en-US", ruleset: "spellout-ordinal")
    return Native.ordinal(number, locale, ruleset) if Native.active?

    Cldr.ordinal(number, locale: locale, ruleset: ruleset)
  end

  # The gregorian calendar symbol tables for a locale: months, days,
  # dayPeriods — wide/abbreviated contexts under their CLDR keys.
  def self.calendar_symbols(locale)
    return Native.calendar_symbols(locale) if Native.active?

    Cldr.calendar_symbols(locale)
  end

  # The display name for a code (language, script or territory) in a
  # locale (rhoella#39): Rhoella.display_name("de", locale: "fr") →
  # "allemand"; kind: :language / :script / :territory. nil for a code
  # or locale the package lacks — the locale-function fallback law.
  def self.display_name(code, locale: "en-US", kind: :language)
    return Native.display_name(code, locale, kind: kind) if Native.active?

    Cldr.display_name(code, locale, kind: kind)
  end

  # The CLDR plural category for a number in a locale (delegates to the
  # package-fed evaluator behind the plural selectors). `type:` selects
  # the CLDR table: :cardinal (default) or :ordinal.
  def self.plural_category(number, locale = "en-US", type = :cardinal)
    PluralRules.category(number, locale, type)
  end

  # Join already-localized items with the locale's baked listPattern
  # (the host localizes; rhoella only joins).
  def self.list(items, locale: "en-US", conj: "and", style: "standard")
    return Native.list(items, locale, conj: conj, style: style) if Native.active?

    Cldr.list(items, locale: locale, conj: conj, style: style)
  end

  # The number-symbol record for a locale (rhoella#25): decimal/group/
  # plus/minus/percent signs, minimumGroupingDigits and the decimal
  # pattern — the per-locale symbol set number formatting needs (the
  # plurimath surface). nil for locales the package lacks; CldrError
  # when no package is installed.
  def self.number_symbols(locale)
    return Native.number_symbols(locale) if Native.active?

    Cldr.number_symbols(locale)
  end

  # The number config for a locale (rhoella#35): the symbol record
  # plus "patterns" (the decimal pattern) and "grouping" (primary /
  # secondary sizes read off it) with minimumGroupingDigits as an
  # Integer — the l10n config the number renderer (plurimath)
  # consumes. nil for locales the package lacks; CldrError when no
  # package is installed.
  def self.number_format(locale)
    return Native.number_format(locale) if Native.active?

    Cldr.number_format(locale)
  end

  # Rhoella — a minimal Fluent (FTL) engine for Metanorma (Greek rhoia: the flow).
  #
  # Supported syntax (the Fluent subset Metanorma needs):
  # * messages: `id = pattern`, ids are [A-Za-z][A-Za-z0-9_-]*, terms are
  #   ids with a leading `-`; message attributes `id.attr = pattern`
  # * multiline patterns: continuation lines indented relative to the id
  #   line; the common indent is stripped and lines join with "\n"
  # * placeables: `{ $var }`, message references `{ id }`, member
  #   references `{ id.attr }`, term references `{ -term }` and
  #   `{ -term(key: $v) }`, function references `{ FN($v) }`, string
  #   literals `{"text"}`, number literals `{1.5}`, and selectors
  #   `{ $var -> [key] pattern ... *[other] pattern }` with exact
  #   string matching on the selector value and a mandatory default arm
  # * escapes in string literals: `\"`, `\\`, `\uXXXX` and `\UXXXXXX`;
  #   text has no escape sequences (backslash is literal), matching the
  #   Fluent grammar
  #
  # Fluent semantics preserved (per the upstream resolution fixtures):
  # a missing variable renders as {$name}; a reference to an unknown
  # message or attribute renders as its own literal {id} / {id.attr};
  # a function call resolves through the bundle's registry — the
  # default registry carries NUMBER, hosts register more with
  # Bundle#register, and an unregistered name renders {FN()} (name
  # only, per upstream); term parameters bind WITHOUT the outer
  # variables (only call arguments are visible inside a term); cyclic
  # references fall back to their source form and resolution
  # continues; the number of placeable resolutions per format is
  # bounded. Formats a raw pattern string directly: parses it as a
  # Fluent pattern and resolves it against the variable bag. The entry
  # point for hosts whose catalogs live outside FTL resources (e.g.
  # label vocabularies carrying message values).
  # Options (pass as a final hash): use_isolating (default FALSE —
  # this engine feeds normative publication, and isolation marks in
  # published output are display machinery; hosts that want fluent's
  # bidi isolation pass true), locale (default "en-US"). The options
  # hash keeps the vars bag a trailing literal — a kwargs signature
  # would route it to keywords on Ruby 3+.
  def self.format(pattern, vars = {}, messages = {}, options = {})
    if Native.active? && native_format_options?(options) && native_format_data?(pattern, vars, messages)
      return Native.format(pattern, vars, messages, options.fetch(:locale, "en-US"),
                           use_isolating: options.fetch(:use_isolating, false))
    end

    table = messages.transform_values do |value|
      [Parser.new(value).parse_elements(stop: nil), {}]
    end
    Formatter.new(table, vars, functions: Functions::DEFAULT.dup,
                  locale: options.fetch(:locale, "en-US"),
                  use_isolating: options.fetch(:use_isolating, false)).format_pattern(
      Parser.new(pattern).parse_elements(stop: nil), [])
  end

  # The Rust core's raw-pattern entry point formats with the default
  # registry and the en-US locale; any other option keeps the Ruby path.
  def self.native_format_options?(options)
    options.keys.all? { |key| %i[locale use_isolating].include?(key) }
  end

  # The binding takes UTF-8 strings and scalar variables; array
  # variables and the CESU-8 lone-surrogate form stay on the Ruby path.
  # The core does not yet combine surrogate escapes straddling adjacent
  # string literals (tracked on rhoella-rs), so those patterns stay too.
  def self.native_format_data?(pattern, vars, messages)
    pattern.valid_encoding? &&
      !pattern.match?(/\\u[dD][89A-Fa-f][0-9A-Fa-f]{2}/i) &&
      messages.values.all? { |value| value.is_a?(String) && value.valid_encoding? } &&
      vars.values.all? { |value| value.is_a?(String) || value.is_a?(Numeric) }
  end
  private_class_method :native_format_options?, :native_format_data?

  class Bundle
    DEFAULT_LOCALES = ["en-US"].freeze
    attr_reader :messages, :functions, :locales, :use_isolating

    # `use_isolating` defaults to FALSE. fluent.js and fluent-rs default
    # to true because they target display surfaces; this engine feeds
    # NORMATIVE publication (metanorma documents; kaleidl label
    # catalogs resolve through it), where U+2068/U+2069 marks in the
    # published artifact are wrong — and platform-independent output
    # must not silently change with engine defaults. The 0.1.3 release
    # shipped default-on and broke the downstream kaleidl golden
    # vectors; hosts that want fluent's bidi isolation pass true.
    def initialize(locales: DEFAULT_LOCALES.dup, functions: Functions::DEFAULT.dup,
                   use_isolating: false)
      @messages = {}
      @locales = locales
      @functions = functions
      @use_isolating = use_isolating
    end

    # Register a function callable. Registered functions participate in
    # call expressions `{ FN($x, opt: "v") }`: the callable receives the
    # rendered positional arguments and named options (strings), and
    # returns the rendered string. Argument errors raise FunctionError
    # (rendered as the `FN()` fallback); the registry is per-bundle.
    def register(name, callable)
      @functions[name] = callable
      self
    end

    def add_resource(source)
      Parser.parse(source).each { |message| @messages[message.id] = message }
      self
    end

    def format(id, vars = {}, attribute = nil)
      message = @messages[id]
      raise ResolutionError, "unknown message #{id.inspect}" unless message

      pattern = attribute ? message.attributes[attribute] : message.pattern
      if attribute && pattern.nil?
        raise ResolutionError, "unknown attribute #{attribute.inspect} on #{id.inspect}"
      end
      # The null value ruling: a direct format of a message with no
      # value returns nil — fluent.js and fluent-rs semantics (the
      # ruling is recorded beside the divergence note in
      # tools/run_behavior.rb). Unknown messages, unknown attributes
      # and resolution errors still raise.
      return nil if pattern.nil?

      stack = attribute ? [] : [id]
      Formatter.new(@messages, vars, functions: @functions, locale: @locales.first,
                                    use_isolating: @use_isolating)
                .format_pattern(pattern, stack)
    end

    Message = Struct.new(:id, :pattern, :attributes, keyword_init: true)
  end

  # Fluent parser v3: spec-shaped line machine with junk recovery.
  #
  # Line terminators are CR, LF and CRLF. A message block is its id
  # line plus the lines that follow it: indented lines, blank lines
  # and — while the pattern has unbalanced braces — any line at all
  # (the placeable stays open across unindented lines). Lines whose
  # first character (after indent) begins a `.attr =` construct open a
  # message attribute section. The block ends at a comment or an id
  # line; an unindented non-blank line with balanced braces ends the
  # block and becomes Junk. Entries whose joined pattern fails to parse
  # become Junk; parsing continues.
  #
  # Placeable grammar per the Fluent spec: `{ $var }` (no calls on
  # variables), `{ id }` and `{ id.attr }`, `{ -term }` and
  # `{ -term.attr }` (term attrs in selectors), function references
  # `{ UPPERCASE(args) }` (lowercase callees with arguments are Junk),
  # string literals with \" \\ \uXXXX \UXXXXXX escapes, number
  # literals, and selectors over any of these expressions. Placeable
  # interiors skip newlines: a placeable may span lines.
  class Parser
    ID_LINE = /\A(-?[A-Za-z][A-Za-z0-9_-]*)[ \t]*=[ \t]?(.*)\z/.freeze
    ATTR_LINE = /\A\.([A-Za-z][A-Za-z0-9_-]*)[ \t]*=[ \t]?(.*)\z/.freeze
    COMMENT = /\A\#{1,3}/.freeze
    UPPERCASE = /\A[A-Z][A-Z0-9_-]*\z/.freeze

    class << self
      def parse(source)
        lines = source.split(/\r\n|\r|\n/, -1)
        lines.pop if lines.last&.empty? && lines.size > 1
        messages = []
        block = nil
        lines.each_with_index do |line, i|
          if (match = ID_LINE.match(line))
            messages.concat(close_block(block))
            block = Block.new(id: match[1], value: [match[2]], attrs: {})
            block.current = :value
          elsif COMMENT.match?(line) || (line.strip.empty? && block.nil?)
            messages.concat(close_block(block))
            block = nil
          elsif line.strip.empty?
            next if block.nil?

            # Lookahead: the blank line is interior to the block when a
            # later line continues it (indented, or the pattern is
            # still unbalanced); otherwise the message ends here.
            j = i + 1
            j += 1 while j < lines.length && lines[j].strip.empty?
            nxt = lines[j]
            if nxt&.match?(/\A[ \t]/) || (nxt && unbalanced?(block))
              block.current_section << ""
            else
              messages.concat(close_block(block))
              block = nil
            end
          elsif block && line =~ /\A[ \t]/ &&
                (attr = ATTR_LINE.match(line.strip))
            # An indented `.attr = value` line opens an attribute
            # section of the current message.
            block.attrs[attr[1]] = [attr[2]]
            block.current = attr[1]
          elsif block && (line =~ /\A[ \t]/ || unbalanced?(block))
            # Continuation: indented lines, and — while the pattern has
            # unbalanced braces — unindented lines too (a placeable
            # stays open across them).
            block.current_section << line
          elsif block
            # An unindented, brace-balanced line ends the block; the
            # line itself is junk outside any message.
            messages.concat(close_block(block))
            block = nil
          else
            # Junk outside any message: consumed, parsing continues.
          end
        end
        messages.concat(close_block(block))
        messages.compact
      end

      # A block closes into a Message when its joined patterns parse;
      # a pattern that fails to parse is Junk — the entry is dropped
      # and parsing continues.
      def close_block(block)
        return [] if block.nil?

        [build(block)].compact
      end

      def build(block)
        pattern = parse_section(block.value)
        # An attributes-only message has no value (upstream NoValue).
        pattern = nil if block.value.all? { |l| l.strip.empty? }
        attributes = block.attrs.transform_values { |lines| parse_section(lines) }
        Bundle::Message.new(id: block.id, pattern: pattern, attributes: attributes)
      rescue Rhoella::Error
        nil
      end

      def parse_section(lines)
        prefix = lines.reject(&:empty?)
          .map { |l| l[/\A[ \t]+/, 0]&.length || 0 }.min || 0
        stripped = lines.map { |l| l[prefix..] || "" }
        stripped.shift while stripped.first&.strip&.empty? && stripped.size > 1
        new(stripped.join("\n")).parse_elements(stop: nil)
      end

      def unbalanced?(block)
        raw = (block.value + block.attrs.values.flatten).join("\n")
        open = 0
        in_string = false
        raw.each_char do |ch|
          if in_string
            in_string = false if ch == '"'
          elsif ch == '"'
            in_string = true
          elsif ch == "{"
            open += 1
          elsif ch == "}"
            open -= 1
          end
        end
        open.positive?
      end
    end

    class Block
      attr_accessor :id, :value, :attrs, :current

      def initialize(id:, value:, attrs:)
        @id = id
        @value = value
        @attrs = attrs
        @current = :value
      end

      def current_section
        @current == :value ? @value : @attrs[@current]
      end
    end

    def initialize(raw)
      @raw = raw
      @pos = 0
    end

    # Static analysis: the message and term ids this pattern references
    # (message ids bare, term ids with their leading dash, member
    # attributes stripped), including selectors. Strict hosts walk this
    # against their catalog to fail loudly on unknown references — the
    # engine itself renders unknown references softly, per the upstream
    # fallback fixtures.
    def references
      refs = []
      walk_references = lambda do |elements|
        elements.each do |element|
          case element[0]
          when :message_ref then refs << element[1]
          when :message_attr, :term_attr then refs << element[1]
          when :term_ref then refs << element[1]
          when :select
            walk_references.call([element[1]])
            element[2].each { |(_, arm_elements)| walk_references.call(arm_elements) }
            walk_references.call(element[3])
          end
        end
      end
      walk_references.call(parse_elements(stop: nil))
      refs.uniq
    end

    def parse_elements(stop:)
      elements = []
      buffer = +""
      until @pos >= @raw.length
        if stop == :arm
          scan = @pos
          scan += 1 while @raw[scan] =~ /[ \t\n]/
          if @raw[scan] == "*" || @raw[scan] == "[" || @raw[scan] == "}"
            @pos = scan
            break
          end
        end
        char = @raw[@pos]
        if char == "{"
          flush(buffer, elements)
          buffer = +""
          @pos += 1
          elements << parse_placeable(stop)
        else
          buffer << char
          @pos += 1
        end
      end
      flush(buffer, elements)
      merged = merge_adjacent_text(elements)
      merged
    end

    # Adjacent literal text — including two adjacent string literals
    # each carrying half of a UTF-16 surrogate pair — concatenates.
    # Returns the merged element list (parse_elements' return value).
    def merge_adjacent_text(elements)
      merged = []
      units = nil
      elements.each do |element|
        case element[0]
        when :text
          units ||= []
          element[1].each_char { |c| units << c.ord }
        when :units
          units ||= []
          units.concat(element[1])
        else
          merged << [:text, decode_units(units)] if units
          units = nil
          merged << element
        end
      end
      merged << [:text, decode_units(units)] if units
      merged
    end

    def decode_units(units)
      out = +""
      i = 0
      while i < units.length
        code = units[i]
        if code.between?(0xD800, 0xDBFF) && units[i + 1] &&
           units[i + 1].between?(0xDC00, 0xDFFF)
          out << (0x10000 + ((code - 0xD800) << 10) +
                  (units[i + 1] - 0xDC00)).chr(Encoding::UTF_8)
          i += 2
        elsif code.between?(0xD800, 0xDFFF) || code > 0x10FFFF
          # Lone surrogates and out-of-range code points decode to
          # U+FFFD (a raw \U escape can exceed the Unicode range).
          out << "\u{FFFD}"
          i += 1
        else
          out << code.chr(Encoding::UTF_8)
          i += 1
        end
      end
      out
    end

    def self.decode_units(units)
      new("").send(:decode_units, units)
    end

    private

    def flush(buffer, elements)
      elements << [:text, buffer] unless buffer.empty?
    end

    def skip_placeable_spaces
      @pos += 1 while @raw[@pos] =~ /[ \t\n]/
    end

    # Placeable := "{" Expression "}"
    def parse_placeable(stop)
      skip_placeable_spaces
      if @raw[@pos] == "{"
        @pos += 1
        inner = parse_placeable(stop)
        skip_placeable_spaces
        expect!("}")
        return inner
      end
      if @raw[@pos] == '"'
        element = parse_string_literal(skip_close: true)
        skip_placeable_spaces
        if @raw[@pos, 2] == "->"
          @pos += 2
          return parse_select(element, stop)
        end
        expect!("}")
        return element
      end
      if @raw[@pos] =~ /[0-9-]/ && @raw[@pos..] =~ /\A-?[0-9]+(\.[0-9]+)?/
        match = /\A(-?[0-9]+(?:\.[0-9]+)?)/.match(@raw[@pos..])
        @pos += match[0].length
        element = [:text, match[1]]
        skip_placeable_spaces
        if @raw[@pos, 2] == "->"
          @pos += 2
          return parse_select(element, stop)
        end
        expect!("}")
        return element
      end
      if @raw[@pos] == "$"
        @pos += 1
        name = ident!
        skip_placeable_spaces
        if @raw[@pos, 2] == "->"
          @pos += 2
          return parse_select([:var, name], stop)
        end
        expect!("}")
        [:var, name]
      elsif (m = /\A([A-Za-z-][A-Za-z0-9_-]*)/.match(@raw[@pos..]))
        name = m[1]
        @pos += name.length
        parse_reference(name, stop)
      else
        raise ParseError, "unsupported placeable at #{context}"
      end
    end

    # Reference expressions: message `{ id }`, member `{ id.attr }`,
    # term `{ -term }` / `{ -term.attr }` (attributes only as
    # selectors), functions `{ FN(...) }` (uppercase callee; any callee
    # with parentheses and a lowercase/message/term-attr shape is Junk
    # per the grammar), with optional call arguments on terms and
    # functions.
    def parse_reference(name, stop)
      attribute = nil
      if @raw[@pos] == "."
        @pos += 1
        attribute = ident!
      end
      skip_placeable_spaces
      has_call = @raw[@pos] == "("
      if name.start_with?("-")
        # Term attributes may carry call arguments (upstream:
        # {-ship.gender(style: "chicago") -> ...}); term values may not
        # be selectors.
        args = has_call ? parse_call_arguments : nil
        skip_placeable_spaces
        if @raw[@pos, 2] == "->"
          raise ParseError, "term value may not be a selector" unless attribute

          @pos += 2
          return parse_select([:term_attr, name, attribute, args], stop)
        end
        expect!("}")
        return attribute ? [:term_attr, name, attribute, args] : [:term_ref, name, args]
      elsif UPPERCASE.match?(name)
        unless has_call
          raise ParseError, "function reference requires call arguments"
        end
        args = parse_call_arguments
        skip_placeable_spaces
        if @raw[@pos, 2] == "->"
          @pos += 2
          return parse_select([:func_ref, name, args], stop)
        end
        expect!("}")
        return [:func_ref, name, args]
      else
        # Message callees are Junk per the grammar.
        raise ParseError, "message is not callable" if has_call
        raise ParseError, "message attribute is not callable" if has_call && attribute

        skip_placeable_spaces
        if @raw[@pos, 2] == "->"
          @pos += 2
          element = attribute ? [:message_attr, name, attribute] : [:message_ref, name]
          return parse_select(element, stop)
        end
        expect!("}")
        return attribute ? [:message_attr, name, attribute] : [:message_ref, name]
      end
    end

    # CallArguments := "(" (positional | named)* ")"
    # Returns { named: {name => element}, positional: [elements] }.
    def parse_call_arguments
      expect!("(")
      named = {}
      positional = []
      loop do
        skip_placeable_spaces
        break if @raw[@pos] == ")"

        if (m = /\A([A-Za-z][A-Za-z0-9_-]*)[ \t]*:[ \t]*/.match(@raw[@pos..]))
          @pos += m[0].length
          named[m[1]] = parse_arg_expression
        else
          positional << parse_arg_expression
        end
        skip_placeable_spaces
        if @raw[@pos] == ","
          @pos += 1
        elsif @raw[@pos] != ")"
          raise ParseError, "expected , or ) in call arguments at #{context}"
        end
      end
      expect!(")")
      { named: named, positional: positional }
    end

    # Argument values: string/number literals, variables and
    # references — parsed to the same element shape as placeables.
    def parse_arg_expression
      skip_placeable_spaces
      if @raw[@pos] == '"'
        return parse_string_literal(skip_close: true)
      end
      if @raw[@pos] =~ /[0-9-]/ && @raw[@pos..] =~ /\A-?[0-9]+(\.[0-9]+)?/
        match = /\A(-?[0-9]+(?:\.[0-9]+)?)/.match(@raw[@pos..])
        @pos += match[0].length
        return [:text, match[1]]
      end
      if @raw[@pos] == "$"
        @pos += 1
        [:var, ident!]
      elsif (m = /\A[A-Za-z-][A-Za-z0-9_-]*/.match(@raw[@pos..]))
        @pos += m[0].length
        # Function calls nest in arguments ({ IDENTITY(IDENTITY(1)) });
        # member references resolve ({ IDENTITY(foo.attr) }); a
        # lowercase callee with parentheses stays Junk via the caller.
        if UPPERCASE.match?(m[0]) && @raw[@pos] == "("
          [:func_ref, m[0], parse_call_arguments]
        elsif @raw[@pos] == "."
          @pos += 1
          [:message_attr, m[0], ident!]
        else
          [:message_ref, m[0]]
        end
      else
        raise ParseError, "unsupported argument at #{context}"
      end
    end

    # String literals decode as UTF-16 code units — Fluent semantics:
    # a surrogate pair may straddle two adjacent string literals
    # ({"\uD83D"}{"\uDE02"} is the astral emoji), so the literal keeps
    # its units and adjacent text merges below. Escapes: \" \\ \uXXXX
    # and \UXXXXXX (six hex digits).
    def parse_string_literal(skip_close: false)
      @pos += 1 # opening quote
      units = []
      loop do
        raise ParseError, "unterminated string literal" if @pos >= @raw.length

        char = @raw[@pos]
        if char == '"'
          @pos += 1
          break
        elsif char == "\\"
          esc = @raw[@pos + 1]
          if esc == "u"
            hex = @raw[@pos + 2, 4]
            raise ParseError, "bad unicode escape" unless hex =~ /\A[0-9A-Fa-f]{4}\z/
            units << hex.to_i(16)
            @pos += 6
          elsif esc == "U"
            hex = @raw[@pos + 2, 6]
            raise ParseError, "bad unicode escape" unless hex =~ /\A[0-9A-Fa-f]{6}\z/
            units << hex.to_i(16)
            @pos += 8
          elsif @raw[@pos + 1] && "{}\\\"".include?(esc)
            units << esc.ord
            @pos += 2
          else
            raise ParseError, "bad escape in string literal"
          end
        else
          units << char.ord
          @pos += 1
        end
      end
      skip_placeable_spaces
      expect!("}") unless skip_close
      [:units, units]
    end

    # SelectExpression := expression "->" variants; the default arm is
    # mandatory. Variant keys are matched as raw strings.
    def parse_select(selector, _stop)
      skip_placeable_spaces
      variants = []
      default = nil
      loop do
        skip_placeable_spaces
        default_arm = @raw[@pos] == "*"
        @pos += 1 if default_arm
        unless @raw[@pos] == "["
          raise ParseError, "selector arm expected at #{context}"
        end
        @pos += 1
        close = @raw.index("]", @pos) || raise(ParseError, "unclosed arm key")
        key = @raw[@pos...close].strip
        @pos = close + 1
        skip_placeable_spaces
        elements = parse_elements(stop: :arm)
        variants << [key, elements]
        default = elements if default_arm
        skip_placeable_spaces
        if @raw[@pos] == "}"
          @pos += 1
          break
        end
      end
      raise ParseError, "selector without default arm" if default.nil?

      [:select, selector, variants, default]
    end

    def ident!
      unless (m = /\A[A-Za-z-][A-Za-z0-9_-]*/.match(@raw[@pos..]))
        raise ParseError, "identifier expected at #{context}"
      end
      @pos += m[0].length
      m[0]
    end

    def expect!(char)
      raise ParseError, "expected #{char.inspect} at #{context}" unless @raw[@pos] == char

      @pos += 1
    end

    def context
      @raw[[@pos - 10, 0].max, 20].inspect
    end
  end

  # `messages` maps message ids to Bundle::Message-like pairs
  # [pattern_elements, {attr => elements}]; `Bundle.format` provides
  # its own resources to it, and `Rhoella.format` wraps ad-hoc
  # catalog values in the same shape.
  # Budget bounds the number of placeable resolutions per top-level
  # format — the fluent-rs TooManyPlaceables defense (bomb.yaml).
  class Budget
    LIMIT = 1000

    def initialize
      @spent = 0
    end

    def spend
      @spent += 1
      raise ResolutionError, "too many placeables" if @spent > LIMIT
    end
  end

  class Formatter
    # fluent-rs isolation (pattern.rs): a placeable is wrapped in
    # U+2068/U+2069 when useIsolating is on and the pattern carries more
    # than one element — except bare message references, bare term
    # references and string literals, which are never isolated.
    NOT_ISOLATED_ELEMENTS = %i[text units message_ref term_ref].freeze

    attr_reader :budget

    def initialize(messages, vars, budget = nil, functions: {}, locale: "en-US",
                   use_isolating: false)
      @messages = messages
      @vars = vars || {}
      @budget = budget || Budget.new
      @functions = functions
      @locale = locale
      @use_isolating = use_isolating
    end

    def format_pattern(elements, stack)
      isolate = @use_isolating && elements.length > 1
      elements.map do |element|
        rendered = render_element(element, stack)
        next rendered if !isolate || NOT_ISOLATED_ELEMENTS.include?(element[0])

        "\u{2068}#{rendered}\u{2069}"
      end.join
    end

    private

    def render_element(element, stack)
      case element[0]
      when :text then element[1]
      when :units then decode_units(element[1])
      when :var then format_var(element[1])
      when :message_ref then format_ref(element[1], stack)
      when :message_attr then format_attr_ref(element[1], element[2], stack)
      when :term_ref then format_term(element[1], element[2], stack)
      when :term_attr then format_term_attr(element[1], element[2], element[3], stack)
      when :func_ref then format_function(element[1], element[2], stack)
      when :select then format_select(element, stack)
      end
    end

    def decode_units(units)
      Parser.decode_units(units)
    end

    def entry_pattern(entry)
      entry.is_a?(Bundle::Message) ? entry.pattern : entry[0]
    end

    def entry_attrs(entry)
      entry.is_a?(Bundle::Message) ? entry.attributes : entry[1]
    end

    def format_var(name)
      @budget.spend
      value = @vars[name]
      value.nil? ? "{$#{name}}" : variable_string(value)
    end

    # Fluent list variables: an array external argument renders as its
    # elements joined with ", " (fluent.js semantics) — the join
    # convention the LIST builtin consumes.
    def variable_string(value)
      value.is_a?(Array) ? value.map(&:to_s).join(", ") : value.to_s
    end

    def format_ref(id, stack)
      @budget.spend
      entry = @messages[id]
      return "{#{id}}" unless entry
      return "{#{id}}" if stack.include?(id)
      return "{#{id}}" if entry_pattern(entry).nil?

      format_pattern(entry_pattern(entry), stack + [id])
    end

    def format_attr_ref(id, attr, stack)
      @budget.spend
      entry = @messages[id]
      return "{#{id}.#{attr}}" unless entry

      cycle_key = "#{id}.#{attr}"
      return "{#{cycle_key}}" if stack.include?(cycle_key)

      elements = entry_attrs(entry)[attr]
      return "{#{cycle_key}}" unless elements

      format_pattern(elements, stack + [cycle_key])
    end

    def format_term(id, args, stack)
      @budget.spend
      entry = @messages[id]
      return "{#{id}}" unless entry
      return "{#{id}}" if stack.include?(id)
      return "{#{id}}" if entry_pattern(entry).nil?

      # Term parameters bind WITHOUT the outer variables: upstream
      # semantics — externals are not inherited into term resolution,
      # only the call arguments are visible inside.
      named = args ? args[:named] : {}
      bound = named.transform_values { |element| render_arg(element, stack) }
      Formatter.new(@messages, bound, @budget, functions: @functions, locale: @locale,
                    use_isolating: @use_isolating)
        .format_pattern(entry_pattern(entry), stack + [id])
    end

    def format_term_attr(id, attr, args, stack)
      @budget.spend
      entry = @messages[id]
      return "{#{id}.#{attr}}" unless entry

      elements = entry_attrs(entry)[attr]
      cycle_key = "#{id}.#{attr}"
      return "{#{cycle_key}}" unless elements
      return "{#{cycle_key}}" if stack.include?(cycle_key)

      # Term-attribute parameters bind without outer variables, like
      # term references (upstream: {-ship.gender(style: "chicago")}).
      named = args ? args[:named] : {}
      bound = named.transform_values { |element| render_arg(element, stack) }
      Formatter.new(@messages, bound, @budget, functions: @functions, locale: @locale,
                    use_isolating: @use_isolating)
        .format_pattern(elements, stack + [cycle_key])
    end

    # A function call resolves through the bundle's registry: an
    # unregistered name renders the unknown-function fallback `{FN()}`
    # (name only, per upstream); a registered callable receives the
    # rendered positional arguments and named options, and a
    # FunctionError renders the argument-error fallback `FN()` (no
    # braces, per upstream's arity fixture).
    def format_function(name, args, stack)
      callable = @functions[name]
      return "{#{name}()}" unless callable

      positional = args[:positional].map { |element| render_arg(element, stack) }
      named = args[:named].transform_values { |element| render_arg(element, stack) }
      callable.call(*positional, **named)
    rescue FunctionError
      "#{name}()"
    end

    # Select matching: exact string equality first; then — per Fluent —
    # a numeric selector value falls back to the CLDR plural category
    # for the bundle locale ([one]/[other]-style keys); the default arm
    # is mandatory and matches last.
    def format_select((_tag, selector, variants, default), stack)
      value = render_arg(selector, stack)
      arm = variants.find { |(key, _)| key == value }
      arm ||= plural_arm(variants, value)
      format_pattern(arm ? arm[1] : default, stack)
    end

    def plural_arm(variants, value)
      return unless value.match?(/\A-?\d+(?:\.\d+)?\z/)

      category = PluralRules.category(value, @locale)
      variants.find { |(key, _)| key == category }
    end

    def render_arg(element, stack)
      case element[0]
      when :var then format_var(element[1])
      when :text then element[1]
      when :message_ref
        entry = @messages[element[1]]
        entry ? format_pattern(entry_pattern(entry), stack + [element[1]]) : "{#{element[1]}}"
      else
        format_pattern([element], stack)
      end
    end
  end
end
