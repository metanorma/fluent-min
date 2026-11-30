# frozen_string_literal: true

require "digest"
require "json"

module Rhoella
  # The sealed CLDR data package loader (vendor/cldr/): compact JSON
  # artifacts baked offline from unicode-org/cldr-json at the release
  # pinned in manifest.json (CLDR 49 as shipped — see tools/bake_cldr.rb
  # for the pipeline). Every read is lazy and checksum-verified against
  # the manifest seal; a corrupted or stale artifact raises CldrError
  # instead of silently serving wrong locale data (the normative-output
  # law). No side effects at require: the first load happens on first
  # use, artifacts are parsed once and deep-frozen.
  module Cldr
    DATA_DIR = File.expand_path("../../../vendor/cldr", __dir__)

    # The conjunction option name → the baked listPattern type.
    LIST_TYPES = { "and" => "standard", "or" => "or", "unit" => "unit" }.freeze

    class << self
      # The pinned CLDR release the package was baked from.
      def release
        manifest["cldr_release"]
      end

      # The locale set the package carries.
      def locales
        manifest["locales"]
      end

      # The plural rule table for a locale ({"one" => "i = 1 and v = 0",
      # …} in CLDR evaluation order), cardinal by default; nil when the
      # locale is not in the package (the caller falls back to "other").
      def plural_rules(locale, type: :cardinal)
        table = load_artifact("plural-rules.json")[type.to_s]
        return unless table

        table[resolve(locale, table.keys)]
      end

      # The gregorian calendar symbol tables for a locale (months,
      # days, dayPeriods — wide/abbreviated contexts, CLDR keys).
      def calendar_symbols(locale)
        key = resolve(locale, calendar_locales)
        return unless key

        load_artifact("calendars/#{key}.json")["gregorian"]
      end

      # The baked listPattern tables ({locale => {"types" => …}}) —
      # the catalog-addressable data surface behind #list.
      def list_patterns
        load_artifact("list-patterns.json")["locales"]
      end

      # Join already-localized items with the locale's listPattern
      # (start/middle/end/"2" composition). Locales or types the package
      # lacks fall back to the bare ", " join — the same fallback law as
      # plurals.
      def list(items, locale: "en-US", conj: "and", style: "standard")
        raise CldrError, "unknown list style #{style.inspect}" unless style == "standard"

        type = LIST_TYPES[conj]
        raise CldrError, "unknown list conjunction #{conj.inspect}" unless type

        key = resolve(locale, list_locales)
        patterns = key && load_artifact("list-patterns.json").dig("locales", key, "types", type)
        return items.join(", ") unless patterns

        compose_list(items.map(&:to_s), patterns)
      end

      # Spell a number with the locale's RBNF rules. `ruleset` accepts
      # the surface names ("spellout-cardinal" — the locale's citation
      # cardinal as resolved into the artifact's roles) or an explicit
      # ruleset name from the baked groups.
      def spellout(number, locale: "en-US", ruleset: "spellout-cardinal")
        format_rbnf(number, locale, ruleset, "cardinal")
      end

      # The ordinal surface; the artifact's ordinal role is the locale's
      # citation ordinal (masculine where CLDR genders them).
      def ordinal(number, locale: "en-US", ruleset: "spellout-ordinal")
        format_rbnf(number, locale, ruleset, "ordinal")
      end

      # The raw (frozen) rbnf artifact for a locale: roles + the full
      # SpelloutRules/OrdinalRules groups.
      def rbnf(locale)
        key = resolve(locale, rbnf_locales)
        return unless key

        load_artifact("rbnf/#{key}.json")
      end

      # Verify every artifact in the seal (CI gate — no network, no
      # re-bake; also exercised on every load).
      def verify!
        manifest["artifacts"].each_key { |path| load_artifact(path) }
        true
      end

      private

      # ListPattern composition (CLDR): two items use the "2" pair
      # (falling back to start); more items nest end, then middle, with
      # start at the head.
      def compose_list(items, patterns)
        case items.length
        when 0 then ""
        when 1 then items.first
        else build_list_level(items, patterns, items.length == 2 ? "2" : "end")
        end
      end

      def build_list_level(items, patterns, level)
        if items.length == 2
          format_pair(items[0], items[1], patterns[level] || patterns["start"])
        else
          head = build_list_level(items[0, items.length - 1], patterns,
                                  items.length == 3 ? "start" : "middle")
          format_pair(head, items.last, patterns[level] || patterns["middle"])
        end
      end

      def format_pair(first, second, pattern)
        pattern.gsub("{0}", first).gsub("{1}", second)
      end

      private

      def manifest
        @manifest ||= JSON.parse(File.read(File.join(DATA_DIR, "manifest.json")))
      end

      def load_artifact(path)
        (@artifacts ||= {})[path] ||= begin
          entry = manifest.dig("artifacts", path)
          raise CldrError, "artifact #{path.inspect} is not in the package manifest" unless entry

          actual = Digest::SHA256.file(File.join(DATA_DIR, path)).hexdigest
          unless actual == entry["sha256"]
            raise CldrError, "checksum mismatch for #{path.inspect}: " \
                             "expected #{entry['sha256']}, got #{actual} — the sealed " \
                             "package was modified; re-run tools/bake_cldr.rb"
          end
          deep_freeze(JSON.parse(File.read(File.join(DATA_DIR, path))))
        end
      end

      # Locale resolution: exact key first, then subtags stripped from
      # the right ("en-US" → "en"; "zh-Hant-TW" → "zh-Hant" → "zh").
      def resolve(locale, available)
        parts = locale.to_s.tr("_", "-").split("-")
        until parts.empty?
          candidate = parts.join("-")
          return candidate if available.include?(candidate)

          parts.pop
        end
        nil
      end

      def calendar_locales
        @calendar_locales ||= manifest["artifacts"].keys
                                   .grep(/\Acalendars\/(.+)\.json\z/) { Regexp.last_match(1) }
      end

      def list_locales
        @list_locales ||= load_artifact("list-patterns.json")["locales"].keys
      end

      def rbnf_locales
        @rbnf_locales ||= manifest["artifacts"].keys
                                .grep(/\Arbnf\/(.+)\.json\z/) { Regexp.last_match(1) }
      end

      # RBNF rendering through the baked rules: the surface names map to
      # the artifact's roles ("SpelloutRules/spellout-cardinal" paths —
      # the bake resolved the citation ruleset per locale); any other
      # name is looked up explicitly across OrdinalRules then
      # SpelloutRules by CLDR name (leading % prefixes stripped).
      def format_rbnf(number, locale, ruleset, role)
        data = rbnf(locale) or raise CldrError, no_locale_message(locale, "rbnf")
        path = roles_and_groups(data, ruleset, role)
        group_name, set_name = path.split("/", 2)
        group = (@groups ||= {})[[locale, group_name]] ||= Rbnf::Group.new(
          data[group_name], locale.to_s
        )
        group.format_number(number, set_name)
      end

      def roles_and_groups(data, ruleset, role)
        roles = data["roles"]
        return roles[role] if ruleset == "spellout-#{role}" && roles[role]

        %w[OrdinalRules SpelloutRules].each do |group_name|
          data[group_name].each_key do |key|
            return "#{group_name}/#{key}" if key.delete_prefix("%").delete_prefix("%") == ruleset
          end
        end
        raise CldrError, "ruleset #{ruleset.inspect} not found for this locale " \
                         "(roles: #{roles.inspect})"
      end

      def no_locale_message(locale, kind)
        "no baked #{kind} data for locale #{locale.inspect} (package carries: " \
          "#{locales.join(', ')}; extend LOCALES in tools/bake_cldr.rb and re-bake)"
      end

      def deep_freeze(obj)
        case obj
        when Hash then obj.each { |_, value| deep_freeze(value) }.freeze
        when Array then obj.each { |value| deep_freeze(value) }.freeze
        else obj.freeze
        end
      end
    end
  end
end
