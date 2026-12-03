# frozen_string_literal: true

require "bigdecimal"
require "yaml"

module Rhoella
  # Raised for profile-schema and resolution failures: unknown keys,
  # totality violations, unresolvable languages, unknown formats —
  # loud everywhere, never silently defaulted (SPEC §5).
  class ProfileError < Error; end

  # The number profile interpreter (docs/number-profiles/SPEC.md): the
  # audited metanorma number-formatting vocabulary as declarative YAML
  # profiles — one delta-merge algebra, three axes (inheritance,
  # specialization, localization), one fixed-semantics interpreter.
  #
  # The engine ships CODE only (rhoella#24): profile data resolves in a
  # fixed order — the explicit path (Rhoella::Profiles.data_path =),
  # the installed rhoella-dictionaries gem (lazy, silently skipped when
  # absent), ENV["RHOELLA_PROFILES_DATA"]; none found → ProfileError
  # with the install hint, on first use. The committed vendor/profiles/
  # tree is the dev/test fixture.
  module Profiles
    # The remedy named when no data source resolves.
    MISSING_DATA_MESSAGE = "no number-profile data found — install the " \
      "rhoella-dictionaries gem (or set RHOELLA_PROFILES_DATA, or pass " \
      "Rhoella::Profiles.data_path = ...)".freeze

    # The vocabulary: unknown keys fail loudly at load (SPEC §5).
    STRUCTURE_KEYS = %w[rounding precision notation exponent signs
                        leading_zero radix].freeze
    SYMBOL_KEYS = %w[decimal grouping].freeze
    PROFILE_KEYS = (%w[profile authority schema sources inherits formats] +
                    STRUCTURE_KEYS + SYMBOL_KEYS).freeze

    DEFAULT_PREFIXES = { 2 => "0b", 8 => "0o", 16 => "0x" }.freeze
    AUTO = "auto" # the unset-prefix marker (explicit nil omits — SPEC §8)
    TIE_MODES = { "away" => BigDecimal::ROUND_HALF_UP,
                  "even" => BigDecimal::ROUND_HALF_EVEN }.freeze

    # rhoella#36: number rendering lives in plurimath — the engine keeps
    # the CLDR number config (Rhoella.number_format). This module and
    # Rhoella.render_number are deprecated and removed in a later release.
    DEPRECATION_NOTICE = "rhoella: %s is deprecated (rhoella#36) — numbers " \
      "render in plurimath; rhoella keeps the CLDR number config " \
      "(Rhoella.number_format). It will be removed in a later release.".freeze

    class << self
      # The native core seam (rhoella#31): when the magnus extension is
      # built and required, render_number routes to the Rust engine —
      # byte-identity by construction.
      def native!
        require "rhoella_native_ext"
        @native = RhoellaNative::Profiles
        @native.set_profiles_data_dir(File.expand_path(@data_path)) if @data_path
      end

      def native?
        !@native.nil?
      end

      def data_path=(path)
        warn DEPRECATION_NOTICE % "Rhoella::Profiles.data_path="
        @data_path = path
        reset!
        @native&.set_profiles_data_dir(File.expand_path(path))
      end

      def reset!
        @data_dir = nil
        @cache = nil
        nil
      end

      # Deprecated (rhoella#36): the resolved rules for a profile/format/
      # language combination.
      def resolve(profile: "base", format: nil, lang: "en", delta: nil)
        warn DEPRECATION_NOTICE % "Rhoella::Profiles.resolve"
        resolve_rules(profile: profile, format: format, lang: lang, delta: delta)
      end

      # Chain (SPEC §2): base ⊕ language ⊕ authority ⊕ format. Raises
      # ProfileError for unknown profiles/formats/languages and for
      # totality violations.
      private def resolve_rules(profile: "base", format: nil, lang: "en", delta: nil)
        resolved = merge(merge(base_rules, language_rules(lang)),
                         authority_rules(profile))
        resolved = merge(resolved, format_rules(profile, format)) if format
        # the runtime-caller seam (plurimath#652): an inline format delta
        # merged LAST, under the same algebra as every other operand —
        # an inline delta can never do more than a named format could
        if delta
          raise ProfileError, "the inline format delta must be a mapping" unless delta.is_a?(Hash)

          resolved = merge(resolved, delta)
        end
        totalize!(resolved, lang)
        deep_freeze(resolved)
      end

      # The interpreter (SPEC §4): parse → flip-select (original value)
      # → round/pad → compose → signs → grouping → affixes.
      # Deprecated (rhoella#36).
      def render(value_text, profile: "base", format: nil, lang: "en", delta: nil)
        warn DEPRECATION_NOTICE % "Rhoella.render_number / Rhoella::Profiles.render"
        if native?
          begin
            return delta ?
              @native.render_number_delta(value_text.to_s, profile.to_s, format, lang,
                                          delta.to_yaml) :
              @native.render_number(value_text.to_s, profile.to_s, format, lang)
          rescue RuntimeError => e
            # the magnus seam raises RuntimeError with the core's
            # "ProfileError: …" message — re-type it for the callers
            raise ProfileError, e.message.sub(/\AProfileError: /, "") if
              e.message.start_with?("ProfileError")

            raise
          end
        end

        rules = resolve_rules(profile: profile, format: format, lang: lang, delta: delta)
        original = value_text.to_s.strip
        value = BigDecimal(original)
        mag = value.abs

        mode = select_notation(value, rules)
        plain = apply_precision(mag, original, rules)

        body =
          if mode == "basic"
            render_basic(plain, rules, lang)
          else
            compose_exponent(plain, mode, rules,
                             decimal_glyph(rules, lang))
          end

        body = "0#{body}" if rules["leading_zero"] && body.start_with?(".")
        prefix =
          if original.start_with?("-") then rules.dig("signs", "negative")
          elsif original.start_with?("+") then rules.dig("signs", "positive")
          end
        "#{prefix}#{body}"
      end

      private

      # -- data resolution (the Cldr pattern) --------------------------------

      def data_dir
        @data_dir ||= begin
          resolved = [@data_path, gem_data_path, ENV["RHOELLA_PROFILES_DATA"]]
                     .compact.filter_map do |c|
            expanded = File.expand_path(c)
            next unless File.exist?(expanded)

            expanded
          end.first
          resolved or raise ProfileError, MISSING_DATA_MESSAGE
        end
      end

      def gem_data_path
        require "rhoella/dictionaries"
        Rhoella::Dictionaries::PATH
      rescue LoadError
        nil
      end

      def load_yaml(rel)
        (@cache ||= {})[rel] ||= YAML.safe_load(
          File.read(File.join(data_dir, rel)), permitted_classes: [],
          aliases: false
        ) or raise ProfileError, "empty profile file #{rel.inspect}"
      end

      def base_rules
        load_yaml("base.yml")
      end

      def language_rules(lang)
        path = File.join("languages", "#{lang}.yml")
        return load_yaml(path) if File.exist?(File.join(data_dir, path))

        raise ProfileError,
              "no profile data for language #{lang.inspect} — the authority " \
              "governs its languages (SPEC §2)"
      end

      def raw_profile(name)
        return load_yaml("base.yml") if name == "base"

        path = File.join("authorities", "#{name}.yml")
        return load_yaml(path) if File.exist?(File.join(data_dir, path))

        raise ProfileError, "unknown profile #{name.inspect}"
      end

      # The authority's resolved options: the inherits chain (SPEC §1
      # axis 1) composes at LOAD time — parents first, child deltas over.
      # The chain is validated acyclic by depth (deeper than the tree is
      # long = cycle).
      def authority_rules(name, seen = {})
        raise ProfileError, "profile inheritance cycle at #{name.inspect}" if seen[name]

        raw = raw_profile(name)
        inherited = raw["inherits"]
        return raw unless inherited

        parent = authority_rules(inherited.fetch("profile"), seen.merge(name => true))
        options = raw.reject do |k, _|
          %w[profile authority schema sources inherits formats].include?(k)
        end
        merge(parent, options)
      end

      def format_rules(profile_name, format_name)
        profile_name, format_name =
          if format_name.include?("/")
            format_name.split("/", 2)
          else
            [profile_name, format_name]
          end
        formats = raw_profile(profile_name)["formats"] || {}
        fmt = formats.fetch(format_name) do
          raise ProfileError,
                "unknown format #{format_name.inspect} in profile " \
                "#{profile_name.inspect}"
        end.dup
        if (ext = fmt.delete("extends"))
          parent = ext.fetch("profile", profile_name)
          fmt = merge(format_rules(parent, ext.fetch("format")), fmt)
        end
        validate_keys!(fmt, PROFILE_KEYS - %w[profile authority schema sources inherits], "format")
        fmt
      end

      # -- the algebra: deep per-node merge, nil = removal marker, scalar
      # replaces map (SPEC §1) ----------------------------------------------

      def merge(base, delta)
        return base if delta.nil?
        return delta unless delta.is_a?(Hash) && base.is_a?(Hash)

        delta.each_with_object(base.dup) do |(k, v), acc|
          acc[k] = v.nil? ? nil : merge(acc[k], v)
        end
      end

      def validate_keys!(hash, allowed, what)
        (hash.keys - allowed).each do |k|
          raise ProfileError, "unknown #{what} key #{k.inspect} " \
                              "(allowed: #{allowed.join(', ')})"
        end
      end

      # Totality (SPEC §2): structure keys come from base, symbol keys
      # from the language — the union must be complete after resolution.
      def totalize!(rules, lang)
        missing = (%w[decimal grouping] +
                   %w[rounding precision notation exponent signs
                      leading_zero radix]).reject { |k| rules.key?(k) }
        raise ProfileError, "profile resolved incomplete: missing " \
                            "#{missing.join(', ')}" unless missing.empty?

        if rules["decimal"].is_a?(Hash) &&
           !rules["decimal"].key?(lang) && !rules["decimal"].key?("*")
          raise ProfileError,
                "no decimal glyph for language #{lang.inspect} (keys: " \
                "#{rules['decimal'].keys.join(', ')}) — the authority " \
                "governs its languages"
        end
      end

      def deep_freeze(obj)
        case obj
        when Hash then obj.each { |_, v| deep_freeze(v) }.freeze
        when Array then obj.each { |v| deep_freeze(v) }.freeze
        else obj.freeze
        end
      end

      # -- notation ----------------------------------------------------------

      def select_notation(value, rules)
        Array(rules.dig("notation", "flip")).each do |f|
          # flip selects on the ORIGINAL value (SPEC §4.2); strict bounds
          if f["above"] && value > BigDecimal(f["above"].to_s)
            return f["use"]
          elsif f["below"] && value < BigDecimal(f["below"].to_s)
            return f["use"]
          end
        end
        rules.dig("notation", "primary") || "basic"
      end

      # -- precision (SPEC §4.3) ----------------------------------------------

      TIE_MODES = { "away" => BigDecimal::ROUND_HALF_UP,
                    "even" => BigDecimal::ROUND_HALF_EVEN }.freeze

      def first_sig_power(mag_str)
        int, _, frac = mag_str.partition(".")
        all = int + frac
        lead = all.index(/[1-9]/) || all.length - 1
        int.length - 1 - lead
      end

      def apply_precision(mag, original, rules)
        policy = rules.dig("precision", "policy") || "exact"
        count = rules.dig("precision", "count")
        mode = TIE_MODES.fetch(rules.dig("rounding", "tie") || "away")

        if policy == "exact"
          out = original.sub(/\A\+/, "").sub(/\A-/, "")
          out = out.sub(/\.0+\z/, "") unless out.include?(".")
          return out
        end
        raise ProfileError, "policy #{policy.inspect} needs count" if count.nil?

        p10 = first_sig_power(mag.to_s("F"))
        places =
          case policy
          when "significant" then count - 1 - p10
          when "fractional"  then count
          when "total"       then count - 1 - p10
          end
        out = mag.round(places, mode).to_s("F")
        out = out.sub(/\.0+\z/, "") if places <= 0
        out_int, _, out_frac = out.partition(".")

        case policy
        when "significant" # TRIM trailing zeros
          out_frac = out_frac.sub(/0+\z/, "")
          out_frac.empty? ? out_int : "#{out_int}.#{out_frac}"
        when "fractional" # PAD to exactly count
          "#{out_int}.#{out_frac.ljust(count, '0')}"
        when "total" # PAD to exactly count digits from first significant
          all = (out_int + out_frac).sub(/\A0+(?=\d)/, "")
          pad = count - all.length
          pad.positive? ? "#{out_int}.#{out_frac}#{'0' * pad}" : out
        end
      end

      # -- composition ---------------------------------------------------------

      def decimal_glyph(rules, lang)
        dec = rules["decimal"]
        return dec unless dec.is_a?(Hash)

        dec[lang] || dec["*"] or raise ProfileError,
          "no decimal glyph for language #{lang.inspect}"
      end

      def compose_exponent(plain, mode, rules, dec)
        int, _, frac = plain.partition(".")
        digits = int + frac
        lead = digits.index(/[1-9]/)
        if lead.nil? # zero: pinned coefficient+exponent shape (SPEC §8)
          return mode == "e" ? "0#{rules.dig('exponent', 'glyph')}0"
                             : "0 #{rules.dig('exponent', 'times')} 10^0"
        end

        d = digits[lead..]
        int_len = int.length - lead # ≤ 0 below 1
        exp = int_len - 1
        exp -= exp.modulo(3) if mode == "engineering"
        take = [int_len - exp, 1].max
        mant_int = (d[0...take] || "").ljust(take, "0")
        mant_frac = d[take..].to_s
        if rules.dig("precision", "policy") == "total" &&
           (budget = rules.dig("precision", "count"))
          while mant_int.length + mant_frac.length > budget &&
                mant_frac.end_with?("0")
            mant_frac = mant_frac[0..-2]
          end
        end
        exp_sign = rules.dig("exponent", "sign") == "plus" && exp.positive? ? "+" : ""
        mant = mant_frac.empty? ? mant_int : "#{mant_int}#{dec}#{mant_frac}"
        if mode == "e"
          "#{mant}#{rules.dig('exponent', 'glyph')}#{exp_sign}#{exp}"
        else
          "#{mant} #{rules.dig('exponent', 'times')} 10^#{exp_sign}#{exp}"
        end
      end

      # -- grouping & radix ------------------------------------------------------

      def group_int(digits, cfg)
        return digits if cfg.nil? || cfg["separator"].nil? ||
                         digits.length <= cfg["size"]

        groups = []
        s = digits
        while s.length > cfg["size"]
          groups.unshift(s[-cfg["size"]..])
          s = s[0...-cfg["size"]]
        end
        groups.unshift(s)
        if cfg["hanging"] == "fold" && groups[0].length == 1 && groups.length > 1
          groups[1] = groups[0] + groups[1]
          groups.shift
        end
        groups.join(cfg["separator"])
      end

      def group_frac(digits, cfg)
        return digits if cfg.nil? || cfg["separator"].nil? ||
                         digits.length <= cfg["size"]

        groups = []
        s = digits
        while s.length > cfg["size"]
          groups.push(s[0...cfg["size"]])
          s = s[cfg["size"]..]
        end
        groups.push(s)
        if cfg["hanging"] == "fold" && groups[-1].length == 1 && groups.length > 1
          groups[-2] = groups[-2] + groups[-1]
          groups.pop
        end
        groups.join(cfg["separator"])
      end

      def to_base_digits(int_str, frac_str, base)
        return [int_str, frac_str] if base == 10

        ints = int_str.to_i.to_s(base)
        fracts = +""
        unless frac_str.empty?
          x = BigDecimal("0.#{frac_str}")
          16.times do
            break if x.zero?

            x *= base
            digit = x.to_i
            fracts << digit.to_s(base)
            x -= digit
          end
        end
        [ints, fracts]
      end

      def render_basic(plain, rules, lang)
        int, _, frac = plain.partition(".")
        base = rules.dig("radix", "base")
        int_b, frac_b = to_base_digits(int, frac, base)
        gi = group_int(int_b, rules.dig("grouping", "integer"))
        gf = group_frac(frac_b, rules.dig("grouping", "fraction"))
        dec = decimal_glyph(rules, lang)
        core = gf.empty? ? gi : "#{gi}#{dec}#{gf}"
        p = rules.dig("radix", "prefix")
        prefix =
          if p == AUTO then base == 10 ? nil : DEFAULT_PREFIXES[base]
          else p # nil = explicitly omitted; string = explicit prefix
          end
        cased =
          if base == 16 && rules.dig("radix", "case") == "upper"
            core.tr("a-f", "A-F") # affixes are never case-modified
          else
            core
          end
        "#{prefix}#{cased}#{rules.dig('radix', 'postfix')}"
      end
    end
  end
end
