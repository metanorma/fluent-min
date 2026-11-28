# frozen_string_literal: true

module FluentMin
  class Error < StandardError; end
  class ParseError < Error; end
  class ResolutionError < Error; end

  # Minimal Fluent (FTL) engine for Metanorma.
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
  def self.format(pattern, vars = {}, messages: {})
    table = messages.transform_values { |value| Parser.pattern_of(value) }
    Formatter.new(table, vars).format_pattern(Parser.pattern_of(pattern), 0)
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

  # Pattern AST elements:
  #   [:text, String]
  #   [:var, String]
  #   [:ref, String]
  #   [:select, selector_var, [[key, pattern], ...], default_pattern]
  class Parser
    ID_LINE = /\A(-?[A-Za-z][A-Za-z0-9_-]*)[ \t]*=[ \t]?(.*)\z/.freeze
    COMMENT = /\A(#|##|###)/.freeze

    class << self
      def parse(source)
        messages = []
        current = nil
        indents = []
        source.each_line do |line|
          line = line.chomp("\n").chomp("\r")
          if (match = ID_LINE.match(line))
            messages << build(current, indents) if current
            current = Bundle::Message.new(id: match[1], pattern: match[2])
            indents = []
          elsif COMMENT.match?(line) || line.strip.empty?
            messages << build(current, indents) if current
            current = nil
          elsif current && line =~ /\A[ \t]/
            indents << line
          elsif current && !line[/\A[ \t]+/, 0]
            raise ParseError, "unindented continuation for #{current.id.inspect}: #{line.inspect}"
          elsif current.nil? && !line.strip.empty?
            raise ParseError, "line outside any message: #{line.inspect}"
          end
        end
        messages << build(current, indents) if current
        messages
      end

      def build(message, indents)
        raw = message.pattern
        if indents.any?
          prefix = indents.map { |l| l[/\A[ \t]+/, 0] }.map(&:length).min
          lines = indents.map { |l| l[prefix..] || "" }
          raw = raw.strip.empty? ? lines.join("\n") : ([raw] + lines).join("\n")
        end
        Bundle::Message.new(id: message.id, pattern: pattern_of(raw))
      end

      def pattern_of(raw)
        new(raw).parse_elements(stop: nil)
      end
    end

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
      elements
    end

    private

    def flush(buffer, elements)
      elements << [:text, buffer] unless buffer.empty?
    end

    def parse_placeable(stop)
      skip_spaces
      if @raw[@pos] == "$"
        @pos += 1
        name = ident!
        skip_spaces
        if @raw[@pos, 2] == "->"
          @pos += 2
          return parse_select(name, stop)
        end
        expect!("}")
        [:var, name]
      elsif @raw[@pos] =~ /[A-Za-z-]/
        id = ident!
        skip_spaces
        expect!("}")
        [:ref, id]
      else
        raise ParseError, "unsupported placeable at #{context}"
      end
    end

    def parse_select(name, _stop)
      skip_spaces_and_newlines
      variants = []
      default = nil
      loop do
        skip_spaces_and_newlines
        default_arm = @raw[@pos] == "*"
        @pos += 1 if default_arm
        unless @raw[@pos] == "["
          raise ParseError, "selector arm expected at #{context}"
        end
        @pos += 1
        close = @raw.index("]", @pos) || raise(ParseError, "unclosed arm key")
        key = @raw[@pos...close].strip
        @pos = close + 1
        skip_spaces
        elements = parse_elements(stop: :arm)
        variants << [key, elements]
        default = elements if default_arm
        skip_spaces_and_newlines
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

    def skip_spaces
      @pos += 1 while @raw[@pos] == " " || @raw[@pos] == "\t"
    end

    def skip_spaces_and_newlines
      @pos += 1 while @raw[@pos] =~ /[ \t\n]/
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
