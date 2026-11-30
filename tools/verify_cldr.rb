# frozen_string_literal: true

# The CLDR package gate: two layers, both offline.
#
#   ruby tools/verify_cldr.rb             # layer 1: the seal — every
#                                         # artifact loads through the
#                                         # checksum-verifying loader
#                                         # (this is what CI runs)
#
#   ruby tools/verify_cldr.rb --twitter   # layer 2 (local): the baked
#                                         # artifacts vs twitter_cldr 6.14
#                                         # — spellout, ordinals, calendar
#                                         # symbols and plural categories.
#                                         # twitter_cldr is NOT a gem
#                                         # dependency; this is the
#                                         # retirement equivalence check,
#                                         # run once per bake with the
#                                         # results recorded on the issue.
#
# The twitter layer compares the GATE locales byte-for-byte (exit 1 on
# any mismatch — today en, ja, zh: the locales the audited call sites
# render first); the rest of the baked set is compared informationally,
# because twitter_cldr ships an older CLDR snapshot and its rule data
# drifts from the pinned release (each drift is printed).

require "json"
$LOAD_PATH.unshift(File.expand_path("../reference/ruby", __dir__))
require "rhoella"

# The committed vendor/cldr/ tree is the dev fixture; the loader resolves
# the installed rhoella-cldr gem / ENV when no explicit path is given.
# This tool verifies THE FIXTURE, so it points the loader at it.
Rhoella::Cldr.data_path = File.expand_path("../vendor/cldr", __dir__)

GATE_LOCALES = %w[en ja zh].freeze

# The comparison corpus: dense low range plus the landmark magnitudes
# the documents actually spell.
NUMBERS = ((0..200).to_a + [256, 342, 512, 1000, 1234, 2000, 5000, 10000,
                            12345, 20000, 100_000, 123_456, 1_000_000,
                            2_000_000, 100_000_000, 1_000_000_000,
                            2_000_000_000, 1_000_000_000_000,
                            100_000_000_000_000, 1_000_000_000_000_000,
                            9_000_000_000_000_000]).freeze
PLURAL_NUMBERS = ((0..150).to_a + [1.0, 1.5, 2.0, 21, 101, 111, 1001,
                                   1_000_000]).map(&:to_s).uniq.freeze

def twitter_locale(locale)
  # twitter_cldr keys its resources with underscores and lacks script
  # subtags beyond zh (zh-Hant is not comparable — no same-script
  # reference; reported as skipped).
  locale.tr("-", "_").to_sym
end

def twitter_supported?(locale)
  TwitterCldr.resource_exists?("locales", twitter_locale(locale), "rbnf")
end

def twitter_rule_set(formatter, group, name)
  formatter.rule_set_names_for_group(group).include?(name) ? name : nil
end

# ---------------------------------------------------------------------------
# Layer 1: the seal.
# ---------------------------------------------------------------------------
raise "seal verification failed" unless Rhoella::Cldr.verify!
artifacts = JSON.parse(File.read(File.expand_path("../vendor/cldr/manifest.json", __dir__)))
warn "seal: #{artifacts['artifacts'].size + 1} artifacts verify against the manifest " \
     "(CLDR #{Rhoella::Cldr.release}, locales: #{Rhoella::Cldr.locales.join(' ')})"

# ---------------------------------------------------------------------------
# Layer 2: twitter_cldr equivalence (local only).
# ---------------------------------------------------------------------------
unless ARGV.include?("--twitter")
  warn "twitter_cldr equivalence not requested (run with --twitter locally)"
  exit 0
end

require "twitter_cldr"

failures = []
report = []

compare = lambda do |label, locale, pairs|
  mismatches = pairs.reject { |(input, expected, actual)| expected == actual }
  report << format("%-28s %-4s %5d compared, %5d match%s",
                   label, locale, pairs.size, pairs.size - mismatches.size,
                   mismatches.empty? ? "" : ", #{mismatches.size} MISMATCH")
  mismatches.first(8).each do |(input, expected, actual)|
    report << format("    %s: baked=%s twitter_cldr=%s",
                     input.inspect, expected.inspect, actual.inspect)
    failures << [label, locale, input] if GATE_LOCALES.include?(locale)
  end
end

%w[en ja zh fr de es ru ar ko it pt zh-Hant].each do |locale|
  tl = twitter_locale(locale)
  supported = twitter_supported?(locale)
  formatter = TwitterCldr::Formatters::Rbnf::RbnfFormatter.new(tl)

  # The two spellout surfaces through the baked roles — the artifact's
  # resolved ruleset is compared against twitter_cldr's same-named
  # ruleset (ru/ko resolve to gendered/sinokorean sets in both).
  if supported
    roles = Rhoella::Cldr.rbnf(locale)["roles"]
    %w[cardinal ordinal].each do |role|
      ruleset = roles[role]&.split("/", 2)&.last
      method = role == "ordinal" ? :ordinal : :spellout
      tw_name = twitter_rule_set(formatter, "SpelloutRules", ruleset)
      unless tw_name
        report << format("%-34s %-4s skipped — twitter_cldr has no %s", "#{method}(role)", locale, ruleset)
        next
      end
      pairs = NUMBERS.map do |n|
        [n, Rhoella.send(method, n, locale: locale, ruleset: ruleset),
         formatter.format(n, rule_group: "SpelloutRules", rule_set: tw_name)]
      end
      compare.call("#{method}(#{ruleset})", locale, pairs)
    end
  else
    report << format("%-34s %-4s skipped — twitter_cldr has no #{locale}", "spellout/ordinal", locale)
  end

  # calendar symbols: months wide/abbreviated, days wide/abbreviated,
  # dayPeriods wide.
  if supported
    tw_cal = TwitterCldr.get_locale_resource(tl, "calendars").dig(tl, :calendars, :gregorian)
    mine = Rhoella.calendar_symbols(locale)
    pairs = []
    %w[wide abbreviated].each do |width|
      mine.dig("months", "format", width).each do |key, name|
        pairs << ["month #{width} #{key}", name, tw_cal.dig(:months, :format, width.to_sym, key.to_i)]
      end
      mine.dig("days", "format", width).each do |key, name|
        pairs << ["day #{width} #{key}", name, tw_cal.dig(:days, :format, width.to_sym, key.to_sym)]
      end
    end
    gate_periods, info_periods = [], []
    mine.dig("dayPeriods", "format", "wide").each do |key, name|
      # twitter_cldr stores the dayPeriod tables under :periods; its
      # conversion normalized the CLDR wide context to :abbreviated.
      tw_name = tw_cal.dig(:periods, :format, :abbreviated, key.to_sym) ||
                tw_cal.dig(:periods, :format, :wide, key.to_sym)
      next info_periods << [key, name, tw_name] unless %w[am pm].include?(key)

      gate_periods << [key, name, tw_name]
    end
    compare.call("calendar_symbols(am/pm)", locale, gate_periods)
    info_periods.reject { |(_, expected, actual)| expected == actual }
                .first(4)
                .each do |(key, expected, actual)|
      report << format("    info period %s: baked=%s twitter_cldr=%s (beyond the audited am/pm " \
                       "surface — CLDR-%s data vs twitter_cldr's older snapshot)",
                       key, expected.inspect, actual.inspect, Rhoella::Cldr.release)
    end
    compare.call("calendar_symbols", locale, pairs)
  else
    report << format("%-34s %-4s skipped — twitter_cldr has no #{locale}", "calendar_symbols", locale)
  end

  # plural categories, cardinal + ordinal.
  unless supported
    report << format("%-34s %-4s skipped — twitter_cldr has no #{locale}", "plural_category", locale)
  else
    pairs = PLURAL_NUMBERS.flat_map do |n|
      [:cardinal, :ordinal].map do |type|
        value = n.include?(".") ? n.to_f : Integer(n, 10)
        ["#{type} #{n}", Rhoella.plural_category(value, locale, type),
         TwitterCldr::Formatters::Plurals::Rules.rule_for(value, tl, type).to_s]
      end
    end
    compare.call("plural_category", locale, pairs)
  end

  # list patterns: the baked standard/or/unit tables against
  # twitter_cldr's lists resource (its :default key is the CLDR
  # standard type).
  if supported
    tw_lists = TwitterCldr.get_locale_resource(tl, "lists").dig(tl, :lists)
    mine = Rhoella::Cldr.list_patterns[locale]["types"]
    pairs = mine.filter_map do |type, table|
      tw_type = type == "standard" ? :default : type.to_sym
      next unless tw_lists[tw_type]

      table.filter_map do |key, pattern|
        next unless tw_lists[tw_type].key?(key.to_sym)

        ["#{type} #{key}", pattern, tw_lists[tw_type][key.to_sym]]
      end
    end.flatten(1)
    compare.call("list_patterns", locale, pairs)
  else
    report << format("%-34s %-4s skipped — twitter_cldr has no #{locale}", "list_patterns", locale)
  end
end

puts report.join("\n")
exit 1 unless failures.empty?
warn "gate: #{GATE_LOCALES.join(', ')} byte-identical against twitter_cldr 6.14"
