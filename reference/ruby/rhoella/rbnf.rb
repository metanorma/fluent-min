# frozen_string_literal: true

module Rhoella
  # CLDR RBNF rule evaluator — the spellout subset the baked rule sets
  # use (CLDR 49 via unicode-org/cldr-json), implementing the LDML
  # algorithm (TR35, Rule-Based Number Formatting) over integers:
  #
  # * regular rules keyed by a non-negative base value (the baked key
  #   string; "11000/1000" expresses base 11000 with radix 1000)
  # * the special rules "-x" (negative), "x.x"/"0.x"/"x.0" (fraction
  #   forms; a non-integer input raises — spellout is integer-only
  #   here, loudly), "Inf"/"NaN" (never selected for integers)
  # * `<<` (the quotient number / divisor) and `>>` (the remainder) with
  #   the ICU divisor = highest power of the radix ≤ base; ruleset
  #   references in all four shapes: `<%%set<`, `>>%%set>`, `=%%set=`,
  #   and `=#,##0=` — a decimal FORMAT, rendered with that pattern
  #   (grouping, half-up; integer magnitudes only)
  # * `[optional]` brackets — included unless the number is an even
  #   multiple of the divisor; `[left|right]` — the TR35 alternative:
  #   the pipe's right side renders when the left bracket is omitted
  # * `$(cardinal,one{…}few{…}other{…})$` plural substitutions — the
  #   category of (number / divisor) through Rhoella::PluralRules
  # * multi-variant rule bodies ("a; b; c; fem;gen") render the citation
  #   variant only — the bake cuts them at the first ';'
  #
  # Anything outside this subset (fractions, `<<`/brackets in a negative
  # rule, bracket nesting, an unknown ruleset reference) raises
  # UnsupportedRuleError — never silently wrong (the normative-output
  # law).
  module Rbnf
    class UnsupportedRuleError < ::Rhoella::Error; end

    class Rule
      attr_reader :key, :text, :radix, :number

      # `text` arrives pre-cut at the first ';' (the citation variant).
      # The key is the CLDR base value verbatim: a number ("0", "1000"),
      # a number/radix pair ("11000/1000"), or a special ("-x", "x.x",
      # "Inf", …).
      def initialize(key, text)
        @key = key
        @text = text
        base, _, radix = key.partition("/")
        @radix = radix.empty? ? 10 : Integer(radix, 10)
        @number = /\A\d+\z/.match?(base) ? base.to_i : nil
      end

      def numeric?
        !@number.nil?
      end

      def negative?
        key == "-x"
      end

      # The ICU divisor: the highest power of the radix not exceeding the
      # base value (twitter_cldr's float math verbatim, so selection
      # parity holds).
      def divisor
        @divisor ||= begin
          exp = number.positive? ? (Math.log(number) / Math.log(radix)).ceil : 1
          div = radix**exp
          div > number ? radix**(exp - 1) : div
        end
      end

      def even_multiple_of?(value)
        value % divisor == 0
      end

      def tokens
        @tokens ||= Tokenizer.new(@text).tree
      end

      def substitution_count
        @substitution_count ||= count_substitutions(tokens)
      end

      private

      def count_substitutions(tree)
        tree.sum do |node|
          case node[0]
          when :sub then 1
          when :optional
            count_substitutions(node[1]) + (node[2] ? count_substitutions(node[2]) : 0)
          else 0
          end
        end
      end
    end

    # Tokenizes one rule body into a tree: a list of [:text, s] /
    # [:sub, kind, ref] nodes, with brackets parsed to
    # [:optional, left, right] (right is nil without a pipe).
    class Tokenizer
      TOKEN = /
        \$\((?<ptype>cardinal|ordinal),(?<pcases>[^)]*)\)\$           |
        =(?<eref>%%?[A-Za-z0-9_-]+)=                            |
        =(?<dec>[0#][0#,.]*)=                                   |
        <(?<lref>%%?[A-Za-z0-9_-]+)<                            |
        >(?<rref>%%?[A-Za-z0-9_-]+)>                            |
        (?<larrow><<)                                           |
        (?<rarrow>>{1,3})                                       |
        (?<open>\[) | (?<close>\]) | (?<pipe>\|)                |
        (?<pattern>[0#][0#,.]*)
      /x.freeze

      attr_reader :tree

      def initialize(text)
        @tree = parse(text)
      end

      private

      def parse(text)
        stack = [[]]
        branches = []
        pos = 0
        while (match = TOKEN.match(text, pos))
          literal(text, pos, match.begin(0), stack.last)
          pos = match.end(0)
          emit(match, stack, branches)
        end
        literal(text, pos, text.length, stack.last)
        return stack.first if branches.empty?

        raise UnsupportedRuleError, "unclosed bracket in rbnf rule #{text.inspect}"
      end

      def literal(text, from, to, out)
        out << [:text, text[from...to]] if from < to
      end

      def emit(match, stack, branches)
        if match[:open]
          node = [:optional, [], nil]
          branches << node
          stack.last << node
          stack << node[1]
        elsif match[:close]
          raise UnsupportedRuleError, "unmatched ] in rbnf rule" if branches.empty?

          branches.pop
          stack.pop
        elsif match[:pipe]
          raise UnsupportedRuleError, "| outside brackets in rbnf rule" if branches.empty?

          node = branches.last
          raise UnsupportedRuleError, "nested | in rbnf rule" if node[2]

          node[2] = []
          stack.pop
          stack << node[2]
        elsif match[:larrow]
          stack.last << [:sub, :left, nil]
        elsif match[:rarrow]
          stack.last << [:sub, :right, nil]
        elsif match[:lref]
          stack.last << [:sub, :left, match[:lref]]
        elsif match[:rref]
          stack.last << [:sub, :right, match[:rref]]
        elsif match[:eref]
          stack.last << [:sub, :equals, match[:eref]]
        elsif match[:dec]
          stack.last << [:sub, :decimal, match[:dec]]
        elsif match[:ptype]
          stack.last << [:sub, :plural, [match[:ptype], plural_cases(match[:pcases])]]
        elsif match[:pattern]
          # A bare decimal pattern outside '=' is plaintext (the ICU
          # spellout rules never rely on it; twitter_cldr does the same).
          stack.last << [:text, match[:pattern]]
        end
      end

      def plural_cases(cases)
        cases.scan(/([A-Za-z]+)\{([^}]*)\}/).to_h
      end
    end

    # The rules in CLDR file order: the special rules first, then the
    # numeric rules ascending by base (the selection search relies on
    # the ascending order; a stable sort keeps duplicate-base pairs).
    class RuleSet
      attr_reader :name, :rules

      def initialize(name, rules_hash)
        @name = name
        specials, numerics = rules_hash.map { |key, text| Rule.new(key, text) }
                                       .partition { |rule| !rule.numeric? }
        numerics.sort_by!(&:number)
        @rules = specials + numerics
      end

      # The selection algorithm (LDML: the rule with the highest base
      # value not exceeding the number): negative numbers use the -x
      # rule; a rule with two substitutions whose base is NOT a multiple
      # of its divisor hands an even-multiple number to the PREVIOUS
      # rule (the ICU booster-pair rule). Below the lowest base, the
      # lowest numeric rule applies.
      def rule_for(value)
        return negative_rule if value.negative? && negative_rule

        rule = numeric_rule_for(value.abs)
        return first_numeric_rule unless rule

        if rule.substitution_count == 2 &&
           !rule.even_multiple_of?(rule.number) &&
           rule.even_multiple_of?(value.abs)
          previous_rule_for(rule) || rule
        else
          rule
        end
      end

      def negative_rule
        rules.find(&:negative?)
      end

      def previous_rule_for(rule)
        index = rules.index(rule)
        index.positive? ? rules[index - 1] : nil
      end

      private

      def numeric_rule_for(value)
        rules.select(&:numeric?).reverse_each.find { |rule| rule.number <= value }
      end

      def first_numeric_rule
        rules.find(&:numeric?)
      end
    end

    # A baked ruleset GROUP ("SpelloutRules"): ruleset names keyed by
    # their CLDR name with % prefixes stripped (%% marks private — not
    # user-addressable, reachable through references only).
    class Group
      attr_reader :locale

      def initialize(sets, locale)
        @locale = locale
        @sets = sets.to_h do |key, rules|
          [key.delete_prefix("%").delete_prefix("%"), RuleSet.new(key, rules)]
        end
      end

      def rule_set_for(name)
        @sets[name]
      end

      def format_number(number, set_name)
        set = @sets[set_name.delete_prefix("%").delete_prefix("%")]
        raise UnsupportedRuleError, "ruleset #{set_name.inspect} is not in this group" unless set
        raise UnsupportedRuleError, "#{number.inspect} is not an integer" unless number.is_a?(Integer)

        rule = set.rule_for(number)
        raise UnsupportedRuleError, "no rule for #{number} in #{set_name}" unless rule

        if rule.negative?
          tokens = rule.tokens
          unless tokens.all? { |node| node[0] == :text || node[1] == :right }
            raise UnsupportedRuleError,
                  "the -x rule of #{set_name} uses <<, brackets or =X= — unsupported"
          end
        end
        render(rule.tokens, number, rule, set, rule.negative?)
      end

      private

      def render(nodes, number, rule, set, negative)
        nodes.map do |node|
          case node[0]
          when :text then node[1]
          when :optional
            left, right = node[1], node[2]
            if rule.even_multiple_of?(number.abs)
              right ? render(right, number, rule, set, negative) : ""
            else
              render(left, number, rule, set, negative)
            end
          else substitution(node, number, rule, set, negative)
          end
        end.join
      end

      def substitution(node, number, rule, set, negative)
        kind, ref = node[1], node[2]
        case kind
        when :left
          raise UnsupportedRuleError, "<< is not allowed in a negative rule" if negative

          format_value(number.abs / rule.divisor, ref, set)
        when :right
          # The negative rule substitutes the magnitude; remainders keep
          # the sign otherwise (twitter_cldr semantics).
          magnitude = negative ? number.abs : number.abs % rule.divisor
          format_value(magnitude, ref, set)
        when :equals
          raise UnsupportedRuleError, "=X= is not allowed in a negative rule" if negative

          ref.start_with?("%") ? format_value(number.abs, ref, set) : format_decimal(number.abs, ref)
        when :decimal
          format_decimal(number.abs, ref)
        when :plural
          type, cases = ref
          category = PluralRules.category((number.abs / rule.divisor).to_s, @locale, type)
          cases[category] || cases["other"] || ""
        end
      end

      # A substitution target: a referenced ruleset ("%name" → strip the
      # prefixes) or the current ruleset.
      def format_value(value, ref, set)
        target = ref && (@sets[ref.delete_prefix("%").delete_prefix("%")] ||
          raise(UnsupportedRuleError, "unknown ruleset reference #{ref.inspect}"))
        rule = (target || set).rule_for(value)
        raise UnsupportedRuleError, "no rule for #{value}" unless rule

        render(rule.tokens, value, rule, target || set, rule.negative?)
      end

      # A minimal ICU DecimalFormat pattern ("#,##0", "0", "0.0",
      # "#,##0.#"): three-digit grouping, half-up — the same
      # decimal-string math NUMBER uses; spellout feeds it integers.
      def format_decimal(number, pattern)
        digits = number.abs.to_s.gsub(/(\d)(?=(\d{3})+$)/, '\1,')
        digits = digits.delete(",") unless pattern.include?(",")
        "#{number.negative? ? '-' : ''}#{digits}"
      end
    end
  end
end
