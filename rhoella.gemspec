# frozen_string_literal: true

require_relative "reference/ruby/rhoella"

Gem::Specification.new do |spec|
  spec.name = "rhoella"
  spec.version = "0.1.5"
  spec.authors = ["Metanorma"]
  spec.email = ["open.source@ribose.com"]
  spec.summary = "Rhoella: a minimal Fluent (FTL) engine for Metanorma"
  spec.description = "Rhoella — from the Greek rhoia, the flow — a minimal Fluent localization engine: messages with " \
    "pattern values, variable and message-reference placeables, a function registry with the NUMBER, SPELLOUT, ORDINAL " \
    "and LIST builtins, CLDR plural-category selectors fed by a sealed locale-data package (spellout, ordinals, " \
    "calendar symbols, list patterns — checksum-sealed, loaded lazily), Unicode placeable isolation, and bounded " \
    "resolution with cycle errors."
  spec.homepage = "https://github.com/rhoella/rhoella"
  spec.license = "BSD-2-Clause"

  spec.required_ruby_version = ">= 3.0"
  spec.files = Dir["reference/ruby/**/*.rb", "vendor/cldr/**/*.json", "README.md"]
  spec.require_paths = ["reference/ruby"]
end
