# frozen_string_literal: true

# The CLDR bake pipeline: downloads unicode-org/cldr-json at a pinned
# release and bakes the compact sealed JSON artifacts the engine loads
# (vendor/cldr/). OFFLINE TOOLING — CI never re-bakes; it verifies the
# committed artifacts against manifest.json (tools/verify_cldr.rb, and
# every loader read is checksum-verified at render time).
#
#   ruby tools/bake_cldr.rb                     # pin = CLDR_RELEASE below
#   CLDR_RELEASE=47.0.0 ruby tools/bake_cldr.rb # owner's final call
#
# The pin is ONE constant: CLDR_RELEASE (env CLDR_RELEASE overrides). The
# baked artifacts are committed: a render NEVER generates data (the
# never-generators law); re-baking happens deliberately, with the release
# bump. The .cldr-cache directory is a local fetch cache, not content.
#
# Baked artifacts (all under vendor/cldr/):
#   plural-rules.json        per-locale cardinal + ordinal rule strings,
#                            the exact format Rhoella::PluralRules reads
#                            (compact CLDR rule bodies, @integer/@decimal
#                            samples stripped; category order = CLDR
#                            evaluation order)
#   calendars/<locale>.json  gregorian months (wide/abbreviated), days
#                            (wide/abbreviated), dayPeriods (wide; am/pm
#                            among them)
#   rbnf/<locale>.json       the SpelloutRules and OrdinalRules groups
#                            verbatim (rule text cut at the first ';' —
#                            the citation variant), keyed by CLDR base
#                            value, plus "roles": which ruleset serves
#                            the spellout-cardinal / spellout-ordinal
#                            surfaces for this locale
#   list-patterns.json       per-locale listPattern types standard/or/unit
#                            (start/middle/end/"2" pairs)
#   manifest.json            the seal: the release pin + sha256 per
#                            artifact; the loader verifies every read
#                            against it

require "digest"
require "fileutils"
require "json"
require "net/http"

# ---------------------------------------------------------------------------
# The pins and the locale set (ONE place; extend LOCALES and re-bake to add).
# ---------------------------------------------------------------------------
CLDR_RELEASE = ENV.fetch("CLDR_RELEASE", "49.0.0")

# The cldr-json release is consumed as the immutable release asset (the
# repo's git tags lag the releases; the asset zip IS the release). The
# download URL is a single constant so the data repo can move (owner's
# call). Sources come from the local .cldr-cache extract — re-baking is
# offline after the first fetch.
CLDR_ZIP_URL = "https://github.com/unicode-org/cldr-json/releases/download/" \
               "#{CLDR_RELEASE}/cldr-#{CLDR_RELEASE}-json-full.zip"

LOCALES = %w[en ja zh zh-Hant fr de es ru ar ko it pt].freeze

# The ruleset that serves each surface, per locale, resolved at bake time
# and recorded in rbnf/<locale>.json "roles" so the engine follows the
# artifact instead of carrying locale policy. The ladder head is the
# locale's %spellout-numbering delegation target (CLDR marks the citation
# form that way: `0: =%spellout-cardinal-masculine=`), then the
# deterministic ladder.
CARDINAL_LADDER = %w[spellout-cardinal spellout-cardinal-masculine
                     spellout-cardinal-sinokorean spellout-cardinal-native].freeze
ORDINAL_LADDER = %w[spellout-ordinal spellout-ordinal-masculine
                    spellout-ordinal-sinokorean spellout-ordinal-native].freeze

# Calendar contexts kept (compact per the audited surface; widen by
# editing these lists and re-baking).
MONTH_CONTEXTS = { "format" => %w[wide abbreviated] }.freeze
DAY_CONTEXTS = { "format" => %w[wide abbreviated] }.freeze
DAY_PERIOD_CONTEXTS = { "format" => %w[wide] }.freeze
LIST_TYPES = { "listPattern-type-standard" => "standard",
               "listPattern-type-or" => "or",
               "listPattern-type-unit" => "unit" }.freeze

# ---------------------------------------------------------------------------
# Fetch + helpers. A locale id maps to its cldr-json directory with
# underscores (zh-Hant lives in zh_Hant/).
# ---------------------------------------------------------------------------
CACHE = File.expand_path(ENV.fetch("CLDR_CACHE", ".cldr-cache"), Dir.pwd)
TREE = File.join(CACHE, "cldr-json-#{CLDR_RELEASE}")

# The extracted release tree; downloads and unzips the release asset once
# (system `unzip` — the only non-Ruby tool in the pipeline).
def source(path)
  tree_ready = Dir.exist?(TREE) && !Dir.glob(File.join(TREE, "*")).empty?
  unless tree_ready
    zip_path = File.join(CACHE, "cldr-#{CLDR_RELEASE}-json-full.zip")
    unless File.exist?(zip_path)
      FileUtils.mkdir_p(CACHE)
      puts "download #{CLDR_ZIP_URL}"
      body = Net::HTTP.get(URI(CLDR_ZIP_URL))
      raise "download failed: #{CLDR_ZIP_URL}" if body.bytesize < 1_000_000

      File.binwrite(zip_path, body)
    end
    puts "extract #{zip_path}"
    system("unzip", "-oq", zip_path, "-d", TREE) || raise("unzip failed")
  end
  full = File.join(TREE, path)
  raise "missing in release: #{path}" unless File.exist?(full)

  File.read(full)
end

def cldr_dir(locale) = locale.tr("-", "_")
def dir_locale(dir) = dir.tr("_", "-")

# Directory conventions differ per package (dates/misc use hyphens,
# rbnf uses underscores) — probe candidate paths in order.
def source_any(*candidates)
  found = candidates.find { |candidate| File.exist?(File.join(TREE, candidate)) }
  raise "missing in release: #{candidates.first}" unless found

  source(found)
end

def write_json(path, data, pretty: false)
  FileUtils.mkdir_p(File.dirname(path))
  File.write(path, pretty ? JSON.pretty_generate(data) : JSON.generate(data))
end

# ---------------------------------------------------------------------------
# RBNF: the cldr-json rbnf JSON files only point at the rule text files
# (cldr-rbnf/rbnf/<locale>-SpelloutRules.txt); parse those. Rule order is
# preserved (the evaluator relies on ascending base values), each rule is
# cut at the first ';' (the citation variant — further variants and
# gender/case fragments dropped, which is citation-form semantics).
# ---------------------------------------------------------------------------
def parse_rbnf_group(text)
  sets = {}
  current = nil
  text.each_line do |line|
    if (header = /\A(%%?[A-Za-z0-9_-]+):\s*\z/.match(line))
      current = sets[header[1]] = {}
    elsif current && (rule = /\A([^:]+):\s*(.*);\s*\z/.match(line))
      # Key = the CLDR base value verbatim ("0", "-x", "x.x", "11000/1000").
      current[rule[1].strip] = rule[2]
    end
  end
  sets
end

def ruleset_exists?(groups, name, public_only: false)
  groups.any? do |group|
    group.key?("%#{name}") || (!public_only && group.key?("%%#{name}"))
  end
end

def resolve_cardinal_role(spellout)
  rule = spellout.dig("%spellout-numbering", "0")
  delegation = rule && /\A=%([A-Za-z0-9_-]+)=\z/.match(rule)&.captures&.first
  [delegation, *CARDINAL_LADDER].compact.find do |name|
    ruleset_exists?([spellout], name, public_only: true)
  end
end

# Role values are group/name paths — the engine follows the artifact with
# zero locale policy of its own. Private (%%) rulesets never serve a role.
def resolve_ordinal_role(spellout, ordinal)
  ORDINAL_LADDER.filter_map do |name|
    next "OrdinalRules/#{name}" if ruleset_exists?([ordinal], name, public_only: true)
    next "SpelloutRules/#{name}" if ruleset_exists?([spellout], name, public_only: true)
  end.first
end

def bake_rbnf(locale)
  puts "rbnf/#{locale}.json"
  group_path = lambda do |group|
    dir = cldr_dir(locale)
    "cldr-rbnf/rbnf/#{dir}-#{group}Rules.txt"
  end
  spellout = parse_rbnf_group(source_any(group_path.call("Spellout")))
  ordinal = if File.exist?(File.join(TREE, group_path.call("Ordinal")))
    parse_rbnf_group(source(group_path.call("Ordinal")))
  else
    {}
  end

  cardinal_role = resolve_cardinal_role(spellout)
  ordinal_role = resolve_ordinal_role(spellout, ordinal)
  raise "no cardinal role for #{locale}" unless cardinal_role

  {
    "cldr_release" => CLDR_RELEASE,
    "locale" => locale,
    "roles" => {
      "cardinal" => cardinal_role && "SpelloutRules/#{cardinal_role}",
      "ordinal" => ordinal_role,
    },
    # Ruleset names keep the CLDR prefix (% public vs %% private); the
    # engine strips it for lookup, matching the ICU naming convention.
    "SpelloutRules" => spellout,
    "OrdinalRules" => ordinal,
  }
end

# ---------------------------------------------------------------------------
# Plurals: supplemental/plurals.json (cardinal) + ordinals.json (ordinal);
# compact rule bodies (samples stripped), CLDR category order preserved.
# ---------------------------------------------------------------------------
def compact_rule(rule)
  rule.split("@").first.strip
end

def bake_plurals
  puts "plural-rules.json"
  cardinal = JSON.parse(source("cldr-core/supplemental/plurals.json"))
                  .dig("supplemental", "plurals-type-cardinal")
  ordinal = JSON.parse(source("cldr-core/supplemental/ordinals.json"))
                .dig("supplemental", "plurals-type-ordinal")
  strip = lambda do |type|
    type.to_h do |locale, rules|
      [locale, rules.to_h { |key, rule| [key.delete_prefix("pluralRule-count-"), compact_rule(rule)] }]
    end
  end
  {
    "cldr_release" => CLDR_RELEASE,
    "cardinal" => strip.call(cardinal),
    "ordinal" => strip.call(ordinal),
  }
end

# ---------------------------------------------------------------------------
# Calendars: ca-gregorian.json per locale, the kept contexts only.
# ---------------------------------------------------------------------------
def keep_contexts(source, kept)
  kept.filter_map do |context, widths|
    kept_widths = source[context]&.slice(*widths)
    [context, kept_widths] if kept_widths
  end.to_h
end

def bake_calendar(locale)
  puts "calendars/#{locale}.json"
  ca_path = lambda do |dir|
    "cldr-dates-full/main/#{dir}/ca-gregorian.json"
  end
  gregorian = JSON.parse(source_any(ca_path.call(locale), ca_path.call(cldr_dir(locale))))
                   .dig("main", dir_locale(cldr_dir(locale)), "dates", "calendars", "gregorian")
  {
    "cldr_release" => CLDR_RELEASE,
    "locale" => locale,
    "gregorian" => {
      "months" => keep_contexts(gregorian["months"], MONTH_CONTEXTS),
      "days" => keep_contexts(gregorian["days"], DAY_CONTEXTS),
      "dayPeriods" => keep_contexts(gregorian["dayPeriods"], DAY_PERIOD_CONTEXTS),
    },
  }
end

# ---------------------------------------------------------------------------
# List patterns: listPatterns.json per locale, the base types only.
# ---------------------------------------------------------------------------
def bake_list_patterns
  puts "list-patterns.json"
  patterns = LOCALES.to_h do |locale|
    lp_path = lambda do |dir|
      "cldr-misc-full/main/#{dir}/listPatterns.json"
    end
    src = JSON.parse(source_any(lp_path.call(locale), lp_path.call(cldr_dir(locale))))
              .dig("main", dir_locale(cldr_dir(locale)), "listPatterns")
    baked = LIST_TYPES.filter_map do |cldr_type, type|
      pair = src[cldr_type]&.slice("start", "middle", "end", "2")
      [type, pair] if pair
    end.to_h
    raise "no listPatterns for #{locale}" if baked.empty?

    [locale, { "cldr_release" => CLDR_RELEASE, "locale" => locale, "types" => baked }]
  end
  { "cldr_release" => CLDR_RELEASE, "locales" => patterns }
end

# ---------------------------------------------------------------------------
# The bake: write every artifact, seal manifest.json with sha256 each.
# ---------------------------------------------------------------------------
artifacts = {}
artifacts["plural-rules.json"] = bake_plurals
LOCALES.each { |locale| artifacts["calendars/#{locale}.json"] = bake_calendar(locale) }
LOCALES.each { |locale| artifacts["rbnf/#{locale}.json"] = bake_rbnf(locale) }
artifacts["list-patterns.json"] = bake_list_patterns

vendor = File.expand_path("../vendor/cldr", __dir__)
manifest = {
  "cldr_release" => CLDR_RELEASE,
  "locales" => LOCALES,
  "artifacts" => artifacts.to_h do |path, data|
    full = File.join(vendor, path)
    write_json(full, data)
    [path, { "sha256" => Digest::SHA256.file(full).hexdigest, "bytes" => File.size(full) }]
  end,
}
write_json(File.join(vendor, "manifest.json"), manifest, pretty: true)
puts "baked #{artifacts.size + 1} artifacts into vendor/cldr (CLDR #{CLDR_RELEASE})"
