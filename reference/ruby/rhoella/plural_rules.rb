# frozen_string_literal: true

module Rhoella
  # CLDR plural rules, the compact rule strings — no ICU dependency:
  # the selector engine resolves [one]/[other]-style variant keys
  # against the bundle locale.
  #
  # The rule strings come from the sealed CLDR package (Rhoella::Cldr,
  # baked from unicode-org/cldr-json at the release pinned in its
  # manifest — cardinal and ordinal tables alike), loaded lazily and
  # checksum-verified. RULES stays as the locale-keyed override table
  # (the pluggability contract): an entry here wins over the package,
  # so a host can pin or patch a locale without re-baking. "other" is
  # implicit (CLDR never lists a rule for it) and the fallback.
  module PluralRules
    RULES = {}.freeze

    # The plural category for a decimal number string in a locale, in
    # CLDR canonical evaluation order (zero, one, two, few, many — the
    # tables keep each locale's entries in that order); the first
    # matching rule wins, "other" otherwise. `type` selects the CLDR
    # table: :cardinal (default) or :ordinal.
    def self.category(number, locale = "en", type = :cardinal)
      rules = RULES[language(locale)] || Cldr.plural_rules(language(locale), type: type)
      return "other" unless rules

      operands = operands_for(number)
      rules.each do |category, rule|
        return category if rule_match?(rule, operands)
      end
      "other"
    end

    def self.language(locale)
      locale.to_s.split(/[-_]/).first
    end

    # CLDR operands for a decimal string: n (absolute value), i
    # (integer digits, leading zeros stripped), v (visible fraction
    # digit count, trailing zeros kept), w (without trailing zeros),
    # f and t (the fraction digits as integers, with/without trailing
    # zeros), e = c (the exponent; Fluent numbers carry none).
    def self.operands_for(number)
      match = /\A-?(\d+)(?:\.(\d+))?\z/.match(number.to_s.strip)
      return unless match

      int, frac = match[1], match[2] || ""
      trimmed = frac.sub(/0+\z/, "")
      {
        "n" => Rational(match[0]),
        "i" => int.sub(/\A0+(?=\d)/, "").to_i,
        "v" => frac.length,
        "w" => trimmed.length,
        "f" => frac.empty? ? 0 : Integer(frac),
        "t" => trimmed.empty? ? 0 : Integer(trimmed),
        "e" => 0,
      }
    end

    # CLDR rule-matching subset: relations joined by and/or; each
    # relation is `operand [% int] (=|!=) value`, where the value side
    # is a comma-separated list of integers, decimals and a..b ranges.
    # The `@integer`/`@decimal` samples trailing a rule are not part of
    # matching and are dropped (the baked rules ship without them).
    def self.rule_match?(rule, operands)
      return false if operands.nil? || rule.nil? || rule.strip.empty?

      rule.split("@").first.split(/\bor\b/).any? do |disjunction|
        disjunction.split(/\band\b/)
                   .all? { |relation| relation_match?(relation, operands) }
      end
    end

    def self.relation_match?(relation, operands)
      match = /\A\s*([niwvftec])\s*(?:%\s*(\d+))?\s*(!?=)\s*(.+?)\s*\z/.match(relation)
      return false unless match

      value = operands[match[1]] || operands["e"]
      value %= Integer(match[2]) if match[2]
      hit = range_list(match[4]).any? do |bound|
        if bound.is_a?(Range)
          value >= bound.begin && value <= bound.end
        else
          value == bound
        end
      end
      match[3] == "=" ? hit : !hit
    end

    def self.range_list(text)
      text.split(",").map do |part|
        if (range = /\A\s*(-?\d+(?:\.\d+)?)\s*\.\.\s*(-?\d+(?:\.\d+)?)\s*\z/.match(part))
          Rational(range[1])..Rational(range[2])
        else
          Rational(part.strip)
        end
      end
    end
  end
end
