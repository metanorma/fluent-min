# frozen_string_literal: true

require_relative "reference/ruby/rhoella/version"

Gem::Specification.new do |spec|
  spec.name = "rhoella"
  spec.version = Rhoella::VERSION
  spec.authors = ["Metanorma"]
  spec.email = ["open.source@ribose.com"]
  spec.summary = "Rhoella: a minimal Fluent (FTL) engine for Metanorma"
  spec.description = "Rhoella — from the Greek rhoia, the flow — a minimal Fluent localization engine: messages with " \
    "pattern values, variable and message-reference placeables, a function registry with the NUMBER, SPELLOUT, ORDINAL " \
    "and LIST builtins, CLDR plural-category selectors fed by a sealed locale-data package (spellout, ordinals, " \
    "calendar symbols, list patterns — checksum-sealed, loaded lazily), Unicode placeable isolation, and bounded " \
    "resolution with cycle errors. Ships CODE only: the locale data is the OPTIONAL rhoella-cldr gem, resolved " \
    "by explicit path, installed gem, or RHOELLA_CLDR_DATA."
  spec.homepage = "https://github.com/rhoella/rhoella"
  spec.license = "BSD-2-Clause"

  spec.required_ruby_version = ">= 3.0"

  # The number profile interpreter's exact decimal arithmetic (a bundled
  # gem on Ruby >= 3.4 / default on older — declared because Ruby 4 no
  # longer ships it on the load path).
  spec.add_dependency "bigdecimal"
  # CODE ONLY (the owner's architecture decision, rhoella#24): the CLDR
  # data is the OPTIONAL rhoella-cldr gem, never this gem's payload —
  # the loader resolves it by explicit path, installed gem, or ENV.
  spec.files = Dir["reference/ruby/**/*.rb", "README.md"]
  spec.require_paths = ["reference/ruby"]
end
