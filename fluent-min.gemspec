# frozen_string_literal: true

require_relative "reference/ruby/fluent_min"

Gem::Specification.new do |spec|
  spec.name = "fluent-min"
  spec.version = "0.1.0"
  spec.authors = ["Metanorma"]
  spec.email = ["open.source@ribose.com"]
  spec.summary = "Minimal Fluent (FTL) engine for Metanorma"
  spec.description = "A minimal Fluent localization engine: messages with " \
    "pattern values, variable and message-reference placeables, selectors " \
    "with exact matching, bounded resolution with cycle errors."
  spec.homepage = "https://github.com/metanorma/fluent-min"
  spec.license = "BSD-2-Clause"

  spec.required_ruby_version = ">= 3.0"
  spec.files = Dir["reference/ruby/**/*.rb", "README.md"]
  spec.require_paths = ["reference/ruby"]
end
