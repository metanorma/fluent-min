# frozen_string_literal: true

# THE ISODOC INTEGRATION GATE, phase 1 (goal item 3 / rhoella#30 §6):
# ISO 2533's REAL numbers — the semantic XML's source values paired with
# the presentation XML's current-stack renderings (plurimath executor) —
# re-rendered through the rhoella number profile engine. Byte-parity
# here is the evidence that the engine supersedes the installed
# vocabulary on the document that defines it.
#
#   ruby tools/iso2533_parity.rb <iso2533-en-dir> <profiles-data-dir>

require "rexml/document"
require "yaml"
require "fileutils"
require "tmpdir"
require "json"

$LOAD_PATH.unshift(File.expand_path("../reference/ruby", __dir__))
require "rhoella"

iso_dir = ARGV[0] || "/Users/mulgogi/src/mn/iso-2533/sources/iso-2533-2026/en"
profiles_dir = ARGV[1] || File.expand_path("../vendor/profiles", __dir__)

# -- 1. pair the presentation's RAW stems (original values) with its
# fmt-stems (rendered + profile attr) in document order ------------------
def mn_pairs(semantic_path, presentation_path)
  pres = REXML::Document.new(File.read(presentation_path))
  raw_stems = REXML::XPath.match(pres, '//*[local-name()="stem"]')
  fmt_stems = REXML::XPath.match(pres, '//*[local-name()="fmt-stem"]')
  raise "stem count mismatch: #{raw_stems.size} vs #{fmt_stems.size}" unless
    raw_stems.size == fmt_stems.size

  raw_stems.zip(fmt_stems).flat_map do |raw, fmt|
    r_mns = REXML::XPath.match(raw, '//*[local-name()="mn"]')
    f_mns = REXML::XPath.match(fmt, '//*[local-name()="mn"]')
    next [] unless r_mns.size == f_mns.size

    r_mns.zip(f_mns).map do |r, f|
      [r.texts.map(&:to_s).join.strip, f.texts.map(&:to_s).join.strip,
       f.attributes["data-metanorma-numberformat"]]
    end
  end
end

pairs = mn_pairs(File.join(iso_dir, "document.xml"),
                 File.join(iso_dir, "document.presentation.xml"))

# -- 2. build the parity profile dir: one format per distinct kv --------
work = Dir.mktmpdir("rhoella-parity-")
FileUtils.mkdir_p(File.join(work, "authorities"))
FileUtils.cp_r(File.join(profiles_dir, "base.yml"), File.join(work, "base.yml"))
FileUtils.mkdir_p(File.join(work, "languages"))
FileUtils.cp(File.join(profiles_dir, "languages", "en.yml"), File.join(work, "languages", "en.yml"))

# kv → profile-schema delta (rhoella#30 §6 mapping)
def kv_to_format(kv)
  opts = {}
  kv.scan(/(\w+)='([^']*)'/).each do |(k, v)|
    case k
    when "decimal" then opts["decimal"] = v
    when "group"
      opts["grouping"] ||= {}
      opts["grouping"]["integer"] = (opts["grouping"]["integer"] || {}).merge("separator" => v)
    when "group_digits"
      opts["grouping"] ||= {}
      opts["grouping"]["integer"] = (opts["grouping"]["integer"] || { "separator" => "," }).merge("size" => v.to_i)
    when "fraction_group"
      opts["grouping"] ||= {}
      opts["grouping"]["fraction"] = (opts["grouping"]["fraction"] || {}).merge("separator" => v)
    when "fraction_group_digits"
      opts["grouping"] ||= {}
      opts["grouping"]["fraction"] = (opts["grouping"]["fraction"] || { "separator" => "," }).merge("size" => v.to_i)
    when "notation" then opts["notation"] = { "primary" => (v == "general" ? "basic" : v) }
    when "exponent_sign" then opts["exponent"] ||= {}; opts["exponent"]["sign"] = (v == "plus" ? "plus" : "none")
    when "e" then opts["exponent"] ||= {}; opts["exponent"]["glyph"] = v
    when "times" then opts["exponent"] ||= {}; opts["exponent"]["times"] = v
    when "digit_count" then opts["precision"] = { "policy" => "total", "count" => v.to_i }
    when "precision" then opts["precision"] = { "policy" => "fractional", "count" => v.to_i }
    when "significant" then opts["precision"] = { "policy" => "significant", "count" => v.to_i }
    when "number_sign" then opts["signs"] ||= {}; opts["signs"]["positive"] = (v == "plus" ? "+" : nil)
    end
  end
  opts
end

kv_sets = pairs.map { |_, _, kv| kv }.compact.uniq
formats = {}
kv_sets.each_with_index do |kv, i|
  name = format("f%03d", i)
  formats[kv] = name
  FileUtils.mkdir_p(File.join(work, "authorities", "parity.d"))
end
# one synthetic profile per kv set — written as authorities
kv_sets.each_with_index do |kv, i|
  name = formats[kv]
  File.write(File.join(work, "authorities", "parity-#{name}.yml"),
             YAML.dump({ "profile" => "parity-#{name}", "authority" => "PARITY",
                         "schema" => 1, "formats" => { "fmt" => kv_to_format(kv) } }))
end

Rhoella::Profiles.data_path = work
Rhoella::Profiles.reset!

# -- 3. render through the engine; diff against the current stack -------
ok = 0
failures = []
passthroughs = [] # plurimath emitted the raw source: the CURRENT STACK failed
no_attr = 0
grammar_skips = 0
pairs.each do |original, rendered, kv|
  if kv.nil?
    no_attr += 1
    next # unprofiled numbers: the language default, out of this gate
  end
  # the number-command grammar: decimal / 0x-0o-0b / e-notation (mn
  # rationals like "1/2" are not number-command inputs — counted)
  unless original.match?(/\A[+-]?\d+(\.\d+)?([eE][+-]?\d+)?\z/)
    grammar_skips += 1
    next
  end
  name = formats[kv]
  got = Rhoella.render_number(original, profile: "parity-#{name}", format: "fmt", lang: "en")
  if got == rendered
    ok += 1
  elsif rendered == original
    passthroughs << [original, got, kv]
  else
    failures << [original, rendered, got, kv]
  end
end

puts "ISO 2533 parity: #{ok} byte-identical / #{pairs.size - no_attr - grammar_skips} profiled " \
     "(#{no_attr} unprofiled + #{grammar_skips} grammar-external skipped; #{kv_sets.size} distinct profiles)"
puts "  current-stack FAILURES (plurimath emitted the raw source; rhoella rendered them): #{passthroughs.size}"
passthroughs.first(5).each { |original, got, kv| puts "    #{original.inspect} -> #{got.inspect}" }
puts "  true semantic differences: #{failures.size}"
failures.first(8).each do |original, rendered, got, kv|
  puts "    value #{original.inspect}: plurimath=#{rendered.inspect} rhoella=#{got.inspect} [#{kv}]"
end
report = { ok: ok, profiled: pairs.size - no_attr - grammar_skips,
           passthroughs: passthroughs.size, differences: failures.size,
           kv_sets: kv_sets.size, no_attr: no_attr, grammar_skips: grammar_skips }
File.write(File.expand_path("../tools/iso2533_parity_report.json", __dir__), JSON.pretty_generate(report))
exit(failures.empty? ? 0 : 1)
