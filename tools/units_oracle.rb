# frozen_string_literal: true

# The units oracle (rhoella#40): generates the JSON-equal parity cases
# the Rust / TypeScript / Python legs are checked against, straight from
# the Ruby reference over the sealed vendor/cldr/ fixture.
#
#   ruby tools/units_oracle.rb OUT.json
#
# The unit set below is the subset of CLDR's table that every baked
# locale carries complete data for in all three forms (checked by the
# gate; the fixture bytes are the rhoella-cldr release).

require "json"

DATA = File.expand_path("../vendor/cldr", __dir__)
$LOAD_PATH.unshift(File.expand_path("../reference/ruby", __dir__))
require "rhoella"
Rhoella::Cldr.data_path = DATA

OUT = ARGV[0] or abort "usage: ruby tools/units_oracle.rb OUT.json"

UNITS = %w[
  length-kilometer length-meter length-centimeter length-mile
  duration-hour duration-minute duration-second duration-day
  mass-kilogram mass-gram mass-tonne
  temperature-celsius temperature-fahrenheit
  volume-liter volume-milliliter volume-cubic-meter
  speed-kilometer-per-hour speed-meter-per-second
  area-hectare area-square-meter area-square-kilometer
  digital-byte digital-kilobit digital-megabyte
  energy-kilojoule energy-kilocalorie power-watt
  pressure-hectopascal frequency-megahertz angle-degree
].freeze
FORMS = %w[long short narrow].freeze
COUNTS = [1, 2, 3, 5, 11, 21, 100, 1.5].freeze
COMPOUND_KINDS = %w[per times power2 power3].freeze

manifest = JSON.parse(File.read(File.join(DATA, "manifest.json")))
locales = manifest["locales"]

names = []
patterns = []
compounds = []
locales.each do |locale|
  UNITS.each do |unit|
    FORMS.each do |form|
      names << [unit, locale, form,
                Rhoella.unit_name(unit, locale: locale, form: form.to_sym)]
    end
  end
  %w[length-kilometer duration-hour mass-kilogram temperature-celsius
     volume-liter speed-kilometer-per-hour digital-byte energy-kilojoule].each do |unit|
    COUNTS.each do |count|
      patterns << [unit, count, locale, "long",
                   Rhoella.unit_pattern(unit, count: count, locale: locale)]
    end
  end
  FORMS.each do |form|
    COMPOUND_KINDS.each do |kind|
      compounds << [kind, locale, form,
                    Rhoella.unit_compound_pattern(kind.to_sym, locale: locale,
                                                          form: form.to_sym)]
    end
  end
end

payload = {
  "cldr_release" => manifest["cldr_release"],
  "units" => UNITS,
  "forms" => FORMS,
  "counts" => COUNTS,
  "cases" => {
    "names" => names,
    "patterns" => patterns,
    "compounds" => compounds,
  },
}
File.write(OUT, "#{JSON.generate(payload)}\n")
puts "units oracle: #{names.size} names, #{patterns.size} patterns, " \
     "#{compounds.size} compounds (#{locales.size} locales) -> #{OUT}"
