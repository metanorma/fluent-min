# frozen_string_literal: true

require "digest"
require "json"

module Rhoella
  # The sealed CLDR data package loader and the RBNF evaluator: lazy,
  # checksum-verified loads of the baked locale data — spellout,
  # ordinals, calendar symbols, list patterns, plural rules.
  #
  # The engine ships CODE only. The data is the OPTIONAL rhoella-cldr
  # companion package (the owner's architecture decision, rhoella#24),
  # resolved in a fixed order: the explicit path (Rhoella::Cldr.data_path
  # =), the installed rhoella-cldr gem (lazy require — silently skipped
  # when absent), ENV["RHOELLA_CLDR_DATA"]; none found → CldrError with
  # the install hint, on first use. Only the locale surfaces read the
  # package (spellout/ordinals/list/plural categories/calendar symbols —
  # the numeric plural SELECT arm included); pattern resolution without
  # them never touches it. The monorepo's committed
  # vendor/cldr/ is the dev/test fixture — specs and CI point the loader
  # at it explicitly.
  module Cldr
    # The remedy named when no data source resolves.
    MISSING_PACKAGE_MESSAGE = "no CLDR data package found — install the rhoella-cldr gem " \
      "(or set RHOELLA_CLDR_DATA, or pass Rhoella::Cldr.data_path = ...)".freeze

    # The conjunction option name → the baked listPattern type.
    LIST_TYPES = { "and" => "standard", "or" => "or", "unit" => "unit" }.freeze

    class << self
      # The explicit data-path seam (hosts/tests): point the loader at a
      # sealed package directory, bypassing the gem/ENV resolution.
      # Resets the resolved path and the derived caches (the per-dir
      # artifact caches survive — the seal is immutable).
      def data_path=(path)
        @data_path = path
        reset!
      end

      # Clear resolution and the caches derived from it (hosts/tests
      # manipulating ENV call this; data_path= does it internally).
      def reset!
        @data_dir = nil
        @calendar_locales = nil
        @list_locales = nil
        @rbnf_locales = nil
        @groups = nil
        nil
      end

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

      # The number-symbol record for a locale (rhoella-cldr#1): the
      # decimal/group/plus/minus/percent signs, the minimumGroupingDigits
      # and the decimal pattern — the per-locale symbol set number
      # formatting needs (the plurimath surface). nil for locales the
      # package lacks (the fallback law, like plurals).
      def number_symbols(locale)
        table = load_artifact("number-symbols.json")["locales"]
        table[resolve(locale, table.keys)]
      end

      # The number config for a locale (rhoella#35 — the one number
      # surface the engine keeps; numbers render in plurimath): the
      # record above with the decimal pattern under "patterns" and the
      # grouping sizes read off it — primary is the rightmost group,
      # secondary the one before it when it is a fixed size
      # ("#,##,##0.###" → 3 / 2; "#,##0.###" → 3 / nil) — and
      # minimumGroupingDigits as an Integer. nil for locales the
      # package lacks.
      def number_format(locale)
        record = number_symbols(locale)
        return unless record

        pattern = record["decimal_pattern"]
        record.reject { |key, _| key == "decimal_pattern" }.merge(
          "minimum_grouping_digits" => record["minimum_grouping_digits"].to_i,
          "patterns" => { "decimal" => pattern },
          "grouping" => grouping_sizes(pattern),
        )
      end

      private def grouping_sizes(pattern)
        runs = pattern.to_s.split(".").first.to_s.split(",").map { |run| run.count("#0") }
        secondary = runs.length > 1 && runs[-2] > 1 ? runs[-2] : nil
        { "primary" => runs.last, "secondary" => secondary }
      end

      # The display name for a code (language, script or territory) in a
      # locale (rhoella#39): the CLDR localenames tables baked into the
      # package. `kind` is :language / :script / :territory (or the
      # strings CLDR uses: "languages" / "scripts" / "territories"). nil
      # for a code or locale the package lacks — the same fallback law
      # as the other locale functions.
      DISPLAY_KINDS = {
        language: "languages", script: "scripts", territory: "territories",
        languages: "languages", scripts: "scripts", territories: "territories",
      }.freeze

      def display_name(code, locale = "en-US", kind: :language)
        table = DISPLAY_KINDS[kind.to_sym]
        raise CldrError, "unknown display-name kind #{kind.inspect}" unless table

        key = resolve(locale, display_name_locales)
        return unless key

        load_artifact("display-names/#{key}.json").dig(table, code.to_s)
      end

      def display_name_locales
        @display_name_locales ||= manifest["artifacts"].keys
                                         .grep(%r{\Adisplay-names/(.+)\.json\z}) { Regexp.last_match(1) }
                                         .reject { |key| key == "manifest" }
      end

      # The units surface (rhoella#40): per-locale unit display names and
      # pluralized unit patterns from the CLDR units tables. `form` is
      # :long (default), :short, or :narrow. The LOUD law: a unit the
      # bake does not carry raises CldrError — never an English fallback;
      # an unknown locale returns nil through the subtag ladder, like the
      # other locale functions. Numbers are rendered by plurimath; these
      # are the localized names and patterns it composes with.
      UNIT_FORMS = { long: "long", short: "short", narrow: "narrow",
                     "long" => "long", "short" => "short", "narrow" => "narrow" }.freeze

      def unit_name(unit, locale: "en-US", form: :long)
        record = unit_record(unit, locale, form)
        return unless record

        record["displayName"] or
          raise CldrError, "no display name for unit #{unit.inspect} (form #{form.inspect})"
      end

      def unit_pattern(unit, count: 1, locale: "en-US", form: :long)
        record = unit_record(unit, locale, form)
        return unless record

        patterns = record["patterns"] || {}
        category = PluralRules.category(count.to_s, locale)
        patterns[category] || patterns["other"] or
          raise CldrError, "no unit pattern for unit #{unit.inspect} " \
                           "(category #{category.inspect}, form #{form.inspect})"
      end

      # The compound patterns a form carries: per, times, power2, power3.
      # A kind the form lacks raises CldrError (loud, never composed from
      # English punctuation).
      def unit_compound_pattern(kind, locale: "en-US", form: :long)
        form_key = resolve_unit_form(form)
        locale_key = resolve(locale, unit_locales)
        return unless locale_key

        compound = load_artifact("units/#{locale_key}.json").dig("compound", form_key) || {}
        compound[kind.to_s] or
          raise CldrError, "no compound unit pattern #{kind.inspect} " \
                           "(available: #{compound.keys.join(', ')})"
      end

      def unit_locales
        @unit_locales ||= manifest["artifacts"].keys
                                  .grep(%r{\Aunits/(.+)\.json\z}) { Regexp.last_match(1) }
                                  .reject { |key| key == "manifest" }
      end

      private def unit_record(unit, locale, form)
        form_key = resolve_unit_form(form)
        locale_key = resolve(locale, unit_locales)
        return unless locale_key

        record = load_artifact("units/#{locale_key}.json").dig("forms", form_key, unit.to_s)
        record or raise CldrError, "the package carries no unit #{unit.inspect} " \
                                   "(form #{form_key.inspect}, locale #{locale_key.inspect})"
      end

      private def resolve_unit_form(form)
        UNIT_FORMS[form.to_sym] or raise CldrError, "unknown unit form #{form.inspect}"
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

      # Locate the installed rhoella-cldr gem's data directory without
      # triggering a full RubyGems stub scan (which costs seconds outside
      # Bundler). Returns nil when the companion gem is absent.
      def gem_data_path
        return ::Rhoella::Cldr::Data::PATH if defined?(::Rhoella::Cldr::Data::PATH)

        if defined?(Gem) && (spec = Gem.loaded_specs["rhoella-cldr"])
          return File.join(spec.gem_dir, "data")
        end

        if (on_path = find_on_load_path("rhoella/cldr/data.rb"))
          require on_path
          return ::Rhoella::Cldr::Data::PATH
        end

        return nil if defined?(Bundler)

        find_in_gem_paths
      rescue LoadError
        nil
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

      # The resolved package directory, in the fixed resolution order:
      # explicit path → installed rhoella-cldr gem → ENV. An absent
      # source (nonexistent path) falls through to the next one; when
      # nothing resolves, the install hint raises. A source that exists
      # but does not carry the seal is broken — loud CldrError naming
      # it, never a silent substitution of different data.
      def data_dir
        @data_dir ||= check_candidate(@data_path) ||
          check_candidate(gem_data_path) ||
          check_candidate(ENV["RHOELLA_CLDR_DATA"]) or
          raise CldrError, MISSING_PACKAGE_MESSAGE
      end

      def check_candidate(candidate)
        return nil unless candidate

        expanded = File.expand_path(candidate)
        return nil unless File.exist?(expanded)
        raise CldrError, broken_path_message(expanded) unless package?(expanded)

        expanded
      end

      def package?(candidate)
        File.file?(File.join(candidate, "manifest.json"))
      end

      def find_on_load_path(relpath)
        $LOAD_PATH.each do |dir|
          full = File.join(dir, relpath)
          return full if File.file?(full)
        end
        nil
      end

      def find_in_gem_paths
        return nil unless defined?(Gem)

        candidates = Gem.path.flat_map do |base|
          Dir.glob(File.join(base, "gems", "rhoella-cldr-[0-9]*", "data"))
        end.select { |dir| package?(dir) }
        return nil if candidates.empty?

        candidates.max_by { |dir| gem_dir_version(dir) }
      end

      def gem_dir_version(dir)
        dirname = File.basename(File.dirname(dir))
        Gem::Version.new(dirname.delete_prefix("rhoella-cldr-"))
      rescue ArgumentError
        Gem::Version.new("0")
      end

      def broken_path_message(path)
        "the CLDR data path #{path.inspect} carries no manifest.json — not a sealed package " \
          "(point data_path:/RHOELLA_CLDR_DATA at the package directory, or reinstall the " \
          "rhoella-cldr gem)"
      end

      def manifest
        (@manifests ||= {})[data_dir] ||=
          JSON.parse(File.read(File.join(data_dir, "manifest.json")))
      end

      def load_artifact(path)
        dir = data_dir
        ((@artifacts ||= {})[dir] ||= {})[path] ||= begin
          entry = manifest.dig("artifacts", path)
          raise CldrError, "artifact #{path.inspect} is not in the package manifest" unless entry

          raw = File.binread(File.join(dir, path))
          actual = Digest::SHA256.hexdigest(raw)
          unless actual == entry["sha256"]
            raise CldrError, "checksum mismatch for #{path.inspect}: " \
                             "expected #{entry['sha256']}, got #{actual} — the sealed " \
                             "package was modified; re-run tools/bake_cldr.rb"
          end
          raw.force_encoding(Encoding::UTF_8)
          deep_freeze(JSON.parse(raw))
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
