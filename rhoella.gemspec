# frozen_string_literal: true

require_relative "reference/ruby/rhoella/version"

Gem::Specification.new do |spec|
  spec.name = "rhoella"
  spec.version = Rhoella::VERSION
  spec.authors = ["Metanorma"]
  spec.email = ["open.source@ribose.com"]
  spec.summary = "Rhoella: the localization engine for normative publishing (Fluent + sealed locale data + number profiles)"
  spec.description = "Rhoella — from the Greek rhoia, the flow — the localization engine for normative publishing: " \
    "a Fluent (FTL) engine (messages, placeables, a function registry, isolation, bounded resolution) plus the " \
    "sealed locale layer for standards rendering — CLDR spellout/ordinals/calendar symbols/list patterns/plural " \
    "categories via the optional rhoella-cldr gem, and the number profile system: the audited Metanorma number " \
    "formatting vocabulary (ISO/IEC Directives, SI Brochure, ITU) as declarative YAML profiles rendered by ONE " \
    "Rust core, bound natively for every runtime (rhoella#31) with byte-identity across languages as publication " \
    "integrity. Ships CODE only: data is the OPTIONAL rhoella-cldr / rhoella-dictionaries gems, resolved by " \
    "explicit path, installed gem, or environment."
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
