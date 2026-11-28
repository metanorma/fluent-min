# frozen_string_literal: true

module Rhoella
  class Error < StandardError; end
  class ParseError < Error; end
  class ResolutionError < Error; end

  # Rhoella — a minimal Fluent (FTL) engine for Metanorma (Greek rhoia: the flow).
  #
  # Supported syntax (the Fluent subset Metanorma needs):
  # * messages: `id = pattern`, ids are [A-Za-z][A-Za-z0-9_-]*, terms are
  #   ids with a leading `-`
  # * multiline patterns: continuation lines indented relative to the id
  #   line; the common indent is stripped and lines join with "\n"
  # * placeables: `{ $var }`, message references `{ id }` / `{ -term }`,
  #   and selectors `{ $var -> [key] pattern ... *[other] pattern }`
  #   with exact string matching on the selector value and a mandatory
  #   default arm
  # * escapes in text: `\{`, `\}` and `\\`
  #
  # Fluent semantics preserved: a missing variable renders as its own
  # literal `{ name }` (soft fallback); message references resolve with
  # the same variable bag; resolution depth is bounded and cycles raise.
  # Formats a raw pattern string directly: parses it as a Fluent
  # pattern and resolves it against the variable bag. The entry point
  # for hosts whose catalogs live outside FTL resources (e.g. label
  # vocabularies carrying message values).
  def self.format(pattern, vars = {}, messages = {})
    table = messages.transform_values do |value|
      Parser.new(value).parse_elements(stop: nil)
    end
    Formatter.new(table, vars).format_pattern(
      Parser.new(pattern).parse_elements(stop: nil), 0)
  end

  class Bundle
    MAX_DEPTH = 5

    attr_reader :messages

    def initialize
      @messages = {}
    end

    def add_resource(source)
      Parser.parse(source).each { |message| @messages[message.id] = message }
      self
    end

    def format(id, vars = {})
      message = @messages[id]
      raise ResolutionError, "unknown message #{id.inspect}" unless message

      table = @messages.transform_values(&:pattern)
      Formatter.new(table, vars).format_pattern(message.pattern, 0)
    end

    Message = Struct.new(:id, :pattern, keyword_init: true)
  end

  # Fluent parser v2: spec-shaped line machine with junk recovery.
  #
  # Line terminators are CR, LF and CRLF. A message block is its id
  # line plus the lines that follow it: indented lines, blank lines
  # and — while the pattern has unbalanced braces — any line at all
  # (the placeable stays open across unindented lines). The block ends
  # at a comment or an id line; an unindented non-blank line with
  # balanced braces ends the block and becomes Junk. Entries whose
  # joined pattern fails to parse become Junk; parsing continues.
  #
  # Placeables: `{ $var }`, message references `{ id }` / `{ -term }`,
  # string literals `{"text"}` (with \uXXXX, \" and \\ escapes),
  # number literals `{1.5}`, and selectors
  # `{ $var -> [key] pattern ... *[other] pattern }` with exact
  # matching and a mandatory default arm. Placeable interiors skip
  # newlines: a placeable may span lines.
  class Parser
    ID_LINE = /\A(-?[A-Za-z][A-Za-z0-9_-]*)[ \t]*=[ \t]?(.*)\z/.freeze
    COMMENT = /\A\#{1,3}/.freeze

    Entry = Struct.new(:message, keyword_init: true)

    class << self
      def parse(source)
        lines = source.split(/\r\n|\r|\n/, -1)
        lines.pop if lines.last&.empty? && lines.size > 1
        messages = []
        block = nil
        lines.each_with_index do |line, i|
          if (match = ID_LINE.match(line))
            messages.concat(close_block(block))
            block = Block.new(id: match[1], head: match[2], lines: [])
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
              block.lines << ""
            else
              messages.concat(close_block(block))
              block = nil
            end
          elsif block && (line =~ /\A[ \t]/ || unbalanced?(block))
            # Continuation: indented lines, and — while the pattern has
            # unbalanced braces — unindented lines too (a placeable
            # stays open across them).
            block.lines << line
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

      # A block closes into a Message when its joined pattern parses;
      # a pattern that fails to parse is Junk — the entry is dropped
      # and parsing continues.
      def close_block(block)
        return [] if block.nil?

        [build(block)].compact
      end

      def build(block)
        lines = [block.head] + block.lines
        prefix = lines.reject(&:empty?)
          .map { |l| l[/\A[ \t]+/, 0]&.length || 0 }.min || 0
        stripped = lines.map { |l| l[prefix..] || "" }
        stripped.shift while stripped.first&.strip&.empty? && stripped.size > 1
        joined = stripped.join("\n")
        pattern = new(joined).parse_elements(stop: nil)
        Bundle::Message.new(id: block.id, pattern: pattern)
      rescue Rhoella::Error
        nil
      end

      def unbalanced?(block)
        raw = ([block.head] + block.lines).join("\n")
        open = 0
        escaped_run = false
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

    Block = Struct.new(:id, :head, :lines, keyword_init: true)

    def initialize(raw)
      @raw = raw
      @pos = 0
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
        elsif char == "\\" && @raw[@pos + 1] && "{}\\".include?(@raw[@pos + 1])
          buffer << @raw[@pos + 1]
          @pos += 2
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
        elsif code.between?(0xD800, 0xDFFF)
          out << "\u{FFFD}"
          i += 1
        else
          out << code.chr(Encoding::UTF_8)
          i += 1
        end
      end
      out
    end

    private

    def flush(buffer, elements)
      elements << [:text, buffer] unless buffer.empty?
    end

    def skip_placeable_spaces
      @pos += 1 while @raw[@pos] =~ /[ \t\n]/
    end

    def parse_placeable(stop)
      skip_placeable_spaces
      if @raw[@pos] == '"'
        return parse_string_literal
      end
      if @raw[@pos] =~ /[0-9-]/ && @raw[@pos..] =~ /\A-?[0-9]+(\.[0-9]+)?[ \t\n]*\}/
        match = /\A(-?[0-9]+(?:\.[0-9]+)?)[ \t\n]*\}/.match(@raw[@pos..])
        @pos += match[0].length
        return [:text, match[1]]
      end
      if @raw[@pos] == "$"
        @pos += 1
        name = ident!
        skip_placeable_spaces
        if @raw[@pos, 2] == "->"
          @pos += 2
          return parse_select(name, stop)
        end
        expect!("}")
        [:var, name]
      elsif @raw[@pos] =~ /[A-Za-z-]/
        id = ident!
        skip_placeable_spaces
        expect!("}")
        [:ref, id]
      else
        raise ParseError, "unsupported placeable at #{context}"
      end
    end

    # String literals decode as UTF-16 code units — Fluent semantics:
    # a surrogate pair may straddle two adjacent string literals
    # ({"\uD83D"}{"\uDE02"} is the astral emoji), so the literal keeps
    # its units and adjacent text merges below.
    def parse_string_literal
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
      expect!("}")
      [:units, units]
    end

    def parse_select(name, _stop)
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

      [:select, name, variants, default]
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

  class Formatter
    # `messages` maps message ids to ALREADY-PARSED pattern element
    # arrays; `Bundle.format` parses its own resources into it.
    def initialize(messages, vars)
      @messages = messages
      @vars = vars || {}
    end

    def format_pattern(elements, depth)
      raise ResolutionError, "message nesting too deep" if depth > Bundle::MAX_DEPTH

      elements.map do |element|
        case element[0]
        when :text then element[1]
        when :var then format_var(element[1])
        when :ref then format_ref(element[1], depth)
        when :select then format_select(element, depth)
        end
      end.join
    end

    private

    def format_var(name)
      value = @vars[name]
      value.nil? ? "{#{name}}" : value.to_s
    end

    def format_ref(id, depth)
      elements = @messages[id]
      raise ResolutionError, "reference to unknown message #{id.inspect}" unless elements

      format_pattern(elements, depth + 1)
    end

    def format_select((_tag, name, variants, default), depth)
      selector = format_var(name)
      arm = variants.find { |(key, _)| key == selector }
      format_pattern(arm ? arm[1] : default, depth + 1)
    end
  end
end
